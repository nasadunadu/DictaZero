import Foundation

extension AppState {
    public static let keychainWriteFailedMessage = "❌ 钥匙串写入失败，请解锁系统钥匙串后重试"

    /// Atomically migrates a legacy voucher code stored inside the `volc_speech_api_key` Keychain slot
    /// into the dedicated `doubao_asr_voucher_code` slot, clearing the legacy slot ONLY after the new slot write succeeds.
    @discardableResult
    public static func migrateLegacyVolcVoucherSlotIfNeeded(
        rawVolcSlot: String,
        saveVoucher: (String) -> Bool = { KeychainHelper.saveDoubaoVoucherCode($0) },
        clearVolcSlot: () -> Bool = { KeychainHelper.saveVolcSpeechAPIKey("") }
    ) -> Bool {
        guard CloudAuthClient.isVoucherCode(rawVolcSlot) else { return false }
        let migratedCode = CloudAuthClient.normalizedVoucherCode(rawVolcSlot)
        guard saveVoucher(migratedCode) else { return false }
        _ = clearVolcSlot()
        return true
    }

    public func saveLLMProviderDraft(provider: LLMProviderOption, baseURL: String, modelName: String, apiKey: String) {
        let cleanModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalModel = cleanModel.isEmpty ? provider.defaultModelName : cleanModel
        let cleanURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalURL = cleanURL.isEmpty ? provider.defaultBaseURL : cleanURL

        guard KeychainHelper.saveAPIKey(apiKey, for: provider) else {
            llmActivationErrors[provider] = Self.keychainWriteFailedMessage
            statusBanner = Self.keychainWriteFailedMessage
            return
        }

        llmConfig.providerModels[provider.rawValue] = finalModel
        if provider == .custom {
            llmConfig.customBaseURL = finalURL
        }
        if provider == .volcengine && finalModel.hasPrefix("ep-") {
            UserDefaults.standard.set(finalModel, forKey: "tz_ark_ep_id")
        }
        if llmConfig.selectedProvider == provider {
            llmConfig.modelName = finalModel
            llmConfig.baseURL = finalURL
            apiKeyInput = KeychainHelper.loadAPIKey(for: provider)
            polishEngine.prewarmConnection(baseURL: llmConfig.baseURL, apiKey: apiKeyInput)
        }
        refreshSavedKeyFlags()
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        llmActivationErrors[provider] = nil
        llmProviderBenchmarkSummaries[provider] = nil
        if llmConfig.selectedProvider == provider {
            lastBenchmarkSummary = ""
        }
        let savedKey = KeychainHelper.loadAPIKey(for: provider)
        if savedKey.isEmpty && !PolishEngine.isKeylessLocalEndpoint(finalURL) {
            statusBanner = "已清空「\(provider.shortName)」API Key"
        } else if llmConfig.selectedProvider == provider {
            statusBanner = "✅ 「\(provider.title)」密钥与模型已保存"
        } else {
            statusBanner = "💾 「\(provider.title)」配置已保存（尚未设为当前生效，点击「校验并生效」启用）"
        }
    }

    public func saveVolcSpeechAPIKey() {
        let trimmed = volcSpeechKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if CloudAuthClient.isVoucherCode(trimmed) {
            doubaoVoucherInput = CloudAuthClient.normalizedVoucherCode(trimmed)
            volcSpeechKeyInput = KeychainHelper.loadVolcSpeechAPIKey()
            Task { [weak self] in
                await self?.saveDoubaoVoucherCode()
            }
            return
        }
        guard KeychainHelper.saveVolcSpeechAPIKey(trimmed) else {
            asrActivationErrors[.volcSeedASR] = Self.keychainWriteFailedMessage
            statusBanner = Self.keychainWriteFailedMessage
            return
        }
        volcSpeechKeyInput = KeychainHelper.loadVolcSpeechAPIKey()
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        lastSeedASRProbeSummary = ""
        asrActivationErrors[.volcSeedASR] = nil
        if volcSpeechKeyInput.isEmpty {
            statusBanner = hasDoubaoVoucher
                ? "已清空自有豆包 API Key（当前继续使用已存兑换码）"
                : "已清空豆包语音密钥"
        } else if isUsingDoubaoVoucher {
            let remText = voucherProfile.map { String(format: "剩余 %.1f 分钟", $0.remainingMinutes) } ?? "剩余额度"
            statusBanner = "✅ 您自己的豆包 API Key 已保存（将优先用完兑换码\(remText)，用完后自动无缝切换为自有 Key）"
        } else if llmConfig.asrProvider == .volcSeedASR {
            statusBanner = "✅ 您自己的豆包 Seed-ASR 2.0 密钥已保存并生效"
        } else {
            statusBanner = "💾 豆包自有密钥已保存（尚未设为当前生效，点击「校验并切换」启用）"
        }
    }

    public func saveDoubaoVoucherCode() async {
        let trimmed = doubaoVoucherInput.trimmingCharacters(in: .whitespacesAndNewlines)
        asrActivationErrors[.volcSeedASR] = nil
        if trimmed.isEmpty {
            let err = "请先输入兑换码"
            asrActivationErrors[.volcSeedASR] = err
            statusBanner = err
            return
        }
        guard CloudAuthClient.isVoucherCode(trimmed) else {
            let err = "❌ 兑换码格式应为 TZ-XXXX-XXXX（自有密钥请填上方 API Key 输入框）"
            asrActivationErrors[.volcSeedASR] = err
            statusBanner = err
            return
        }
        let code = CloudAuthClient.normalizedVoucherCode(trimmed)
        guard KeychainHelper.saveDoubaoVoucherCode(code) else {
            asrActivationErrors[.volcSeedASR] = Self.keychainWriteFailedMessage
            statusBanner = Self.keychainWriteFailedMessage
            return
        }
        doubaoVoucherInput = code
        voucherProfile = nil
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        statusBanner = "🎟️ 正在校验豆包语音兑换码 \(code)…"

        do {
            let (asrReady, profile) = try await CloudAuthClient.fetchVoucherStatus(code: code)
            voucherProfile = profile
            syncASREngineConfig()
            if profile.revoked {
                let msg = hasOwnVolcSpeechKey
                    ? "⚠️ 该兑换码（\(profile.code)）已停用，当前已自动使用您自己的豆包 API Key"
                    : "⛔ 豆包语音兑换码（\(profile.code)）已停用，请联系发放人或填入自有 API Key"
                if !hasOwnVolcSpeechKey { asrActivationErrors[.volcSeedASR] = msg }
                statusBanner = msg
                return
            }
            if profile.exhausted {
                let msg = hasOwnVolcSpeechKey
                    ? String(format: "✅ 该兑换码时长已用完（已用 %.1f / %.0f 分钟），当前已自动使用您自己的豆包 API Key", profile.usedMinutes, profile.quotaMinutes)
                    : String(format: "⛔ 豆包语音兑换码时长已用完（已用 %.1f / %.0f 分钟），请联系发放人续期或填入自有 API Key", profile.usedMinutes, profile.quotaMinutes)
                if !hasOwnVolcSpeechKey { asrActivationErrors[.volcSeedASR] = msg }
                statusBanner = msg
                return
            }
            guard asrReady else {
                let msg = "⚠️ 云端豆包语音服务暂未就绪，请稍后再试"
                asrActivationErrors[.volcSeedASR] = msg
                statusBanner = msg
                return
            }
            llmConfig.selectASRProvider(.volcSeedASR)
            syncASREngineConfig()
            let noteTag = profile.note.isEmpty ? "" : "（\(profile.note)）"
            let autoSwitchHint = hasOwnVolcSpeechKey ? " · 用完自动切回自有 Key" : ""
            lastSeedASRProbeSummary = String(
                format: "🎟️ 兑换码已激活：%@%@ · 剩余 %.1f / %.0f 分钟%@",
                profile.code, noteTag, profile.remainingMinutes, profile.quotaMinutes, autoSwitchHint
            )
            statusBanner = String(
                format: "✅ 豆包兑换码已生效（剩余 %.1f 分钟%@）",
                profile.remainingMinutes, autoSwitchHint
            )
        } catch {
            let msg = "❌ 兑换码校验失败：\(error.localizedDescription)"
            asrActivationErrors[.volcSeedASR] = msg
            statusBanner = msg
        }
    }

    public func clearDoubaoVoucherCode() {
        guard KeychainHelper.saveDoubaoVoucherCode("") else {
            asrActivationErrors[.volcSeedASR] = Self.keychainWriteFailedMessage
            statusBanner = Self.keychainWriteFailedMessage
            return
        }
        doubaoVoucherInput = ""
        voucherProfile = nil
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        lastSeedASRProbeSummary = ""
        asrActivationErrors[.volcSeedASR] = nil
        statusBanner = hasOwnVolcSpeechKey
            ? "已移除兑换码，已自动切回您自己的豆包 API Key"
            : "已移除豆包语音兑换码"
    }

    public func saveOpenAIASRConfig() {
        var cleanBase = llmConfig.openAIASRBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanBase.isEmpty {
            cleanBase = "https://api.openai.com/v1"
        }
        guard KeychainHelper.saveOpenAIASRAPIKey(openAIASRKeyInput) else {
            asrActivationErrors[.openAIWhisper] = Self.keychainWriteFailedMessage
            statusBanner = Self.keychainWriteFailedMessage
            return
        }
        llmConfig.openAIASRBaseURL = cleanBase
        llmConfig.openAIASRModel = OpenAITranscriptionClient.migrateDeprecatedOpenAIModel(
            llmConfig.openAIASRModel,
            baseURL: llmConfig.openAIASRBaseURL
        )
        openAIASRKeyInput = KeychainHelper.loadOpenAIASROverrideKey()
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        lastOpenAIASRProbeSummary = ""
        asrActivationErrors[.openAIWhisper] = nil
        asrEngine.prewarmCloudSocketIfReady()
        let label = isGroqASRSelected ? "Groq Whisper" : "OpenAI 语音大模型"
        if hasEffectiveOpenAIASRKey {
            let keyNote = isOpenAIASRReusingLLMKey ? "（自动复用 OpenAI 密钥）" : ""
            if llmConfig.asrProvider == .openAIWhisper {
                statusBanner = "✅ \(label)（\(llmConfig.openAIASRModel)）已保存\(keyNote)"
            } else {
                statusBanner = "💾 \(label)（\(llmConfig.openAIASRModel)）已保存\(keyNote)（点击「校验并生效」启用）"
            }
        } else {
            statusBanner = "⚠️ 已保存 \(label) 接口设置，但当前尚未填入有效 API Key"
        }
    }

    public func runOpenAIASRProbe() async {
        guard !isProbingOpenAIASR else { return }
        isProbingOpenAIASR = true
        let isRealtime = OpenAITranscriptionClient.isRealtimeStreamingModel(llmConfig.openAIASRModel)
        let label = isGroqASRSelected ? "Groq Whisper" : (isRealtime ? "OpenAI 实时语音" : "OpenAI 语音")
        lastOpenAIASRProbeSummary = isRealtime
            ? "正在与 \(llmConfig.openAIASRModel) 建立 Realtime WebSocket 握手测速…"
            : "正在向 \(llmConfig.openAIASRModel) 发送 0.35s 音频实测端到端延迟…"
        defer { isProbingOpenAIASR = false }

        guard KeychainHelper.saveOpenAIASRAPIKey(openAIASRKeyInput) else {
            lastOpenAIASRProbeSummary = Self.keychainWriteFailedMessage
            statusBanner = Self.keychainWriteFailedMessage
            return
        }
        openAIASRKeyInput = KeychainHelper.loadOpenAIASROverrideKey()
        syncASREngineConfig()
        let effectiveKey = effectiveOpenAIASRKey

        do {
            let rttMs: Int
            if isRealtime {
                rttMs = try await OpenAIRealtimeASRClient.probeLatency(
                    baseURL: llmConfig.openAIASRBaseURL,
                    model: llmConfig.openAIASRModel,
                    apiKey: effectiveKey
                )
            } else {
                rttMs = try await OpenAITranscriptionClient.probeLatency(
                    baseURL: llmConfig.openAIASRBaseURL,
                    model: llmConfig.openAIASRModel,
                    apiKey: effectiveKey
                )
            }
            let hotCount = min(isRealtime ? 25 : 40, lexiconStore.entries.count)
            let keyMode = isOpenAIASRReusingLLMKey ? "自动复用 OpenAI Key" : "独立密钥"
            lastOpenAIASRProbeSummary = isRealtime
                ? "⚡ 实测通过（\(llmConfig.openAIASRModel)）：Realtime 握手 \(rttMs)ms · \(keyMode) · 支持边说边出字（热词 Top-\(hotCount)）"
                : "⚡ 实测通过（\(llmConfig.openAIASRModel)）：音频上传+转写 \(rttMs)ms · \(keyMode) · 将注入 Top-\(hotCount) 词库提示"
            statusBanner = "⚡ \(label) 连通成功：实测 \(rttMs)ms"
        } catch {
            lastOpenAIASRProbeSummary = "❌ \(label) 连通未通过：\(error.localizedDescription)"
        }
    }

    public func runSeedASRProbe() async {
        guard !isProbingSeedASR else { return }
        isProbingSeedASR = true
        let typedOwn = volcSpeechKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { isProbingSeedASR = false }
        if !typedOwn.isEmpty && !CloudAuthClient.isVoucherCode(typedOwn) {
            guard KeychainHelper.saveVolcSpeechAPIKey(typedOwn) else {
                lastSeedASRProbeSummary = Self.keychainWriteFailedMessage
                statusBanner = Self.keychainWriteFailedMessage
                return
            }
            volcSpeechKeyInput = KeychainHelper.loadVolcSpeechAPIKey()
        }
        let key = KeychainHelper.loadEffectiveDoubaoSpeechCredential(
            voucherExhaustedOrRevoked: isDoubaoVoucherExhaustedOrRevoked
        )
        asrEngine.volcSpeechAPIKey = key
        let isVoucher = CloudAuthClient.isVoucherCode(key)
        lastSeedASRProbeSummary = isVoucher
            ? "正在校验豆包语音兑换码剩余时长与云端通道…"
            : "正在通过国内直连通道实测豆包 Seed-ASR 2.0 双向流…"

        do {
            if CloudAuthClient.isVoucherCode(key) {
                let code = CloudAuthClient.normalizedVoucherCode(key)
                let (asrReady, profile) = try await CloudAuthClient.fetchVoucherStatus(code: code)
                voucherProfile = profile
                guard asrReady else {
                    throw CloudAuthError.serverError("云端豆包语音服务暂未就绪")
                }
                guard !profile.revoked else {
                    throw CloudAuthError.serverError("该兑换码已被停用，请联系发放人")
                }
                guard !profile.exhausted else {
                    throw CloudAuthError.serverError(
                        String(format: "该兑换码时长已用完（已用 %.1f / %.0f 分钟），请联系发放人续期", profile.usedMinutes, profile.quotaMinutes)
                    )
                }
                let rttMs = try await VolcSeedASRClient.probeHandshakeLatency(
                    apiKey: code,
                    customEndpointURL: CloudAuthClient.cloudASRWSURL,
                    useBearerAuth: true
                )
                let noteTag = profile.note.isEmpty ? "" : " · \(profile.note)"
                lastSeedASRProbeSummary = String(
                    format: "🎟️ 兑换码实测通过（%@%@）：剩余 %.1f / %.0f 分钟 · 首帧 %dms",
                    profile.code, noteTag, profile.remainingMinutes, profile.quotaMinutes, rttMs
                )
                statusBanner = String(
                    format: "⚡ 豆包兑换码连通成功（剩余 %.1f 分钟 · %dms）",
                    profile.remainingMinutes, rttMs
                )
            } else {
                let rttMs = try await VolcSeedASRClient.probeHandshakeLatency(apiKey: key)
                let hotCount = min(65, lexiconStore.entries.count)
                lastSeedASRProbeSummary = "⚡ 实测通过（volc.seedasr.sauc.duration）：国内直连握手+首帧 \(rttMs)ms · 已挂载 \(hotCount) 个专属热词"
                statusBanner = "⚡ 豆包 Seed-ASR 2.0 连通成功：首帧 \(rttMs)ms"
            }
        } catch {
            lastSeedASRProbeSummary = "❌ 豆包语音连通未通过：\(error.localizedDescription)"
        }
    }
}
