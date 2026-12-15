import Foundation
import Security

public enum KeychainHelper {
    private static let service = "io.github.typezero.macos"
    private static let legacyAccount = "llm_api_key"
    private static let volcSpeechAccount = "volc_speech_api_key"
    private static let doubaoVoucherAccount = "doubao_asr_voucher_code"
    private static let openAIASRAccount = "openai_asr_api_key"
    private static let cloudJWTAccount = "typezero_cloud_jwt"
    private static let cacheLock = NSLock()
    /// In-memory write-through cache eliminating repeated synchronous `SecItemCopyMatching` IPC on dictation hot paths.
    private static var slotCache: [String: String?] = [:]
    nonisolated(unsafe) static var saveSlotOverrideForTesting: ((String, String) -> Bool)? = nil

    public static func clearMemoryCacheForTesting() {
        cacheLock.lock()
        slotCache.removeAll(keepingCapacity: true)
        cacheLock.unlock()
    }

    @discardableResult
    public static func saveCloudJWT(_ token: String) -> Bool {
        saveAPIKeyInSlot(token, slot: cloudJWTAccount)
    }

    public static func loadCloudJWT() -> String {
        return readSlot(cloudJWTAccount) ?? ""
    }

    @discardableResult
    public static func saveVolcSpeechAPIKey(_ key: String) -> Bool {
        saveSecretInSlot(key, slot: volcSpeechAccount, stripBearer: true, uppercase: false)
    }

    public static func loadVolcSpeechAPIKey() -> String {
        return readSlot(volcSpeechAccount) ?? ""
    }

    @discardableResult
    public static func saveDoubaoVoucherCode(_ code: String) -> Bool {
        saveSecretInSlot(code, slot: doubaoVoucherAccount, stripBearer: false, uppercase: true)
    }

    public static func loadDoubaoVoucherCode() -> String {
        return readSlot(doubaoVoucherAccount) ?? ""
    }

    public static var hasAnyDoubaoCredential: Bool {
        !loadVolcSpeechAPIKey().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !loadDoubaoVoucherCode().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Resolves the effective Doubao Seed-ASR credential:
    /// 1. If a voucher code is saved and NOT known exhausted/revoked, consume the gifted voucher first.
    /// 2. As soon as the voucher is exhausted/revoked (or not configured), automatically fall over to the user's own Doubao API Key.
    /// 3. If only an exhausted voucher exists (no own key), return the voucher so the relay surfaces the exact exhaustion prompt.
    public static func loadEffectiveDoubaoSpeechCredential(voucherExhaustedOrRevoked: Bool) -> String {
        let own = loadVolcSpeechAPIKey().trimmingCharacters(in: .whitespacesAndNewlines)
        let voucher = loadDoubaoVoucherCode().trimmingCharacters(in: .whitespacesAndNewlines)
        if !voucher.isEmpty && !voucherExhaustedOrRevoked {
            return voucher
        }
        if !own.isEmpty {
            return own
        }
        return voucher
    }

    @discardableResult
    public static func saveOpenAIASRAPIKey(_ key: String) -> Bool {
        saveAPIKeyInSlot(key, slot: openAIASRAccount)
    }

    /// Reads ONLY the dedicated override key saved specifically for OpenAI/Groq cloud ASR.
    public static func loadOpenAIASROverrideKey() -> String {
        return readSlot(openAIASRAccount) ?? ""
    }

    /// Effective API key for OpenAI / Groq cloud ASR:
    /// 1. Uses the dedicated `openai_asr_api_key` override slot if configured.
    /// 2. Otherwise automatically reuses the saved OpenAI LLM key (`openai_api_key`) unless the endpoint is Groq (which requires a Groq `gsk_...` key).
    public static func loadEffectiveOpenAIASRAPIKey(for baseURL: String = "https://api.openai.com/v1") -> String {
        let overrideKey = loadOpenAIASROverrideKey().trimmingCharacters(in: .whitespacesAndNewlines)
        if !overrideKey.isEmpty {
            return overrideKey
        }
        if baseURL.lowercased().contains("groq.com") {
            return ""
        }
        return loadAPIKey(for: .openai)
    }

    public static func isReusingOpenAILLMKeyForASR(baseURL: String) -> Bool {
        let overrideKey = loadOpenAIASROverrideKey().trimmingCharacters(in: .whitespacesAndNewlines)
        guard overrideKey.isEmpty, !baseURL.lowercased().contains("groq.com") else { return false }
        return !loadAPIKey(for: .openai).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func providerSlot(for provider: LLMProviderOption) -> String {
        switch provider {
        case .deepseek: return "deepseek_api_key"
        case .volcengine: return "ark_api_key"
        case .dashscope: return "dashscope_api_key"
        case .openai: return "openai_api_key"
        case .gemini: return "gemini_api_key"
        case .anthropic: return "anthropic_api_key"
        case .custom: return "custom_api_key"
        }
    }

    public static func providerSlot(for baseURL: String) -> String {
        return providerSlot(for: LLMProviderOption.infer(from: baseURL))
    }

    public static func hasSavedAPIKey(for provider: LLMProviderOption) -> Bool {
        return !loadAPIKey(for: provider).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @discardableResult
    public static func saveAPIKey(_ key: String, for provider: LLMProviderOption) -> Bool {
        saveAPIKeyInSlot(key, slot: providerSlot(for: provider))
    }

    public static func loadAPIKey(for provider: LLMProviderOption) -> String {
        if let envKey = ProcessInfo.processInfo.environment["TYPEZERO_API_KEY"], !envKey.isEmpty {
            return envKey
        }
        let slot = providerSlot(for: provider)
        if let val = readSlot(slot), !val.isEmpty {
            return val
        }
        if slot == "deepseek_api_key", let legacy = readSlot(legacyAccount), !legacy.isEmpty {
            saveAPIKeyInSlot(legacy, slot: slot)
            return legacy
        }
        return ""
    }

    @discardableResult
    public static func saveAPIKey(_ key: String, for baseURL: String = "https://api.deepseek.com/v1") -> Bool {
        saveAPIKeyInSlot(key, slot: providerSlot(for: baseURL))
    }

    @discardableResult
    private static func saveAPIKeyInSlot(_ key: String, slot: String) -> Bool {
        saveSecretInSlot(key, slot: slot, stripBearer: true, uppercase: false)
    }

    /// Atomic Keychain upsert (`SecItemUpdate` -> `SecItemAdd` on `errSecItemNotFound`):
    /// Never deletes an existing working secret before confirming the write succeeded, and updates in-memory cache ONLY on `errSecSuccess`.
    @discardableResult
    private static func saveSecretInSlot(_ rawKey: String, slot: String, stripBearer: Bool, uppercase: Bool) -> Bool {
        var cleaned = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if stripBearer && cleaned.lowercased().hasPrefix("bearer ") {
            cleaned = String(cleaned.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if uppercase {
            cleaned = cleaned.uppercased()
        }
        if let testOverride = saveSlotOverrideForTesting {
            return testOverride(slot, cleaned)
        }
        if cleaned.isEmpty {
            return deleteSlot(slot)
        }
        guard let data = cleaned.data(using: .utf8) else { return false }

        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: slot
        ]
        let updateAttrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        var status = SecItemUpdate(matchQuery as CFDictionary, updateAttrs as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            cacheLock.lock()
            slotCache.removeValue(forKey: slot)
            cacheLock.unlock()
            return false
        }
        setCachedSlot(slot, value: cleaned)
        return true
    }

    public static func loadAPIKey(for baseURL: String = "https://api.deepseek.com/v1") -> String {
        return loadAPIKey(for: LLMProviderOption.infer(from: baseURL))
    }

    private static func setCachedSlot(_ account: String, value: String?) {
        cacheLock.lock()
        slotCache[account] = value
        cacheLock.unlock()
    }

    private static func readSlot(_ account: String) -> String? {
        cacheLock.lock()
        if let cached = slotCache[account] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        let resolved: String?
        if status == errSecSuccess,
           let data = result as? Data,
           let str = String(data: data, encoding: .utf8) {
            resolved = str
        } else {
            resolved = nil
        }
        setCachedSlot(account, value: resolved)
        return resolved
    }

    @discardableResult
    private static func deleteSlot(_ account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            setCachedSlot(account, value: nil)
            return true
        }
        return false
    }
}
