import Foundation

/// High-level functional domain for scene-aware vocabulary biasing, error correction, and style routing.
public enum SceneDomain: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case coding = "coding"
    case product = "product"
    case chat = "chat"
    case general = "general"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .coding: return L10n.t("domain.coding.title")
        case .product: return L10n.t("domain.product.title")
        case .chat: return L10n.t("domain.chat.title")
        case .general: return L10n.t("domain.general.title")
        }
    }

    public var shortLabel: String {
        switch self {
        case .coding: return L10n.t("domain.coding.short")
        case .product: return L10n.t("domain.product.short")
        case .chat: return L10n.t("domain.chat.short")
        case .general: return L10n.t("domain.general.short")
        }
    }

    public var subtitle: String {
        switch self {
        case .coding: return L10n.t("domain.coding.subtitle")
        case .product: return L10n.t("domain.product.subtitle")
        case .chat: return L10n.t("domain.chat.subtitle")
        case .general: return L10n.t("domain.general.subtitle")
        }
    }

    public var icon: String {
        switch self {
        case .coding: return "chevron.left.forwardslash.chevron.right"
        case .product: return "doc.text.magnifyingglass"
        case .chat: return "bubble.left.and.bubble.right"
        case .general: return "sparkles"
        }
    }

    /// Domains that support explicit per-scene style overrides in StyleView & PersonalizationView.
    public static let styleOverridableDomains: [SceneDomain] = [.coding, .product, .chat]

    public var recommendedStylePresetPrompt: String {
        switch self {
        case .coding:
            return L10n.t("domain.stylePreset.coding")
        case .product:
            return L10n.t("domain.stylePreset.product")
        case .chat:
            return L10n.t("domain.stylePreset.chat")
        case .general:
            return ""
        }
    }
}

/// Fine-grained input box classification detected via macOS Accessibility attributes.
public enum InputFieldKind: String, Codable, Equatable, Hashable, Sendable {
    case compose = "compose"
    case searchOrSingleLine = "searchOrSingleLine"
    case terminal = "terminal"
    case unknown = "unknown"
}

/// Origin of a `LexiconEntry` for ranking, UI provenance, and decay protection.
public enum LexiconSource: String, Codable, Equatable, Hashable, Sendable {
    case manual = "manual"
    case autoLearned = "autoLearned"
    case historyMined = "historyMined"
    case domainPack = "domainPack"
    case imported = "imported"
}

/// Built-in curated domain vocabulary packs (high-signal misheard terms + phonetic aliases).
public enum DomainPackID: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case vibeCoding = "vibeCoding"
    case productGrowth = "productGrowth"
    case businessFinance = "businessFinance"
    case dailySocial = "dailySocial"

    public var id: String { rawValue }

    public var primaryDomain: SceneDomain {
        switch self {
        case .vibeCoding: return .coding
        case .productGrowth: return .product
        case .businessFinance: return .product
        case .dailySocial: return .chat
        }
    }

    public var localizedTitle: String {
        switch self {
        case .vibeCoding: return L10n.t("pack.vibeCoding.title")
        case .productGrowth: return L10n.t("pack.productGrowth.title")
        case .businessFinance: return L10n.t("pack.businessFinance.title")
        case .dailySocial: return L10n.t("pack.dailySocial.title")
        }
    }

    public var localizedDescription: String {
        switch self {
        case .vibeCoding: return L10n.t("pack.vibeCoding.desc")
        case .productGrowth: return L10n.t("pack.productGrowth.desc")
        case .businessFinance: return L10n.t("pack.businessFinance.desc")
        case .dailySocial: return L10n.t("pack.dailySocial.desc")
        }
    }

    public var icon: String {
        switch self {
        case .vibeCoding: return "terminal"
        case .productGrowth: return "chart.line.uptrend.xyaxis"
        case .businessFinance: return "briefcase"
        case .dailySocial: return "message"
        }
    }
}

public struct DomainPackTerm: Hashable, Sendable {
    public let term: String
    public let aliases: [String]
    public let weight: Int

    public init(_ term: String, aliases: [String] = [], weight: Int = 6) {
        self.term = term
        self.aliases = aliases
        self.weight = weight
    }
}

/// Curated, high-signal domain packs designed to maximize ASR/LLM correction without over-biasing.
public enum DomainPackCatalog {
    public static func terms(for pack: DomainPackID) -> [DomainPackTerm] {
        switch pack {
        case .vibeCoding:
            return vibeCodingTerms
        case .productGrowth:
            return productGrowthTerms
        case .businessFinance:
            return businessFinanceTerms
        case .dailySocial:
            return dailySocialTerms
        }
    }

    public static func samplePreviewTerms(for pack: DomainPackID, limit: Int = 6) -> [String] {
        Array(terms(for: pack).prefix(limit).map(\.term))
    }

    /// Converts enabled packs matching the target scene (or bridged domains) into ephemeral `LexiconEntry` items.
    public static func lexiconEntries(
        for enabledPacks: [DomainPackID],
        matchingDomains: Set<SceneDomain>
    ) -> [LexiconEntry] {
        var out: [LexiconEntry] = []
        var seen = Set<String>()
        for pack in enabledPacks where matchingDomains.contains(pack.primaryDomain) {
            for item in terms(for: pack) {
                let lower = item.term.lowercased()
                guard !seen.contains(lower) else { continue }
                seen.insert(lower)
                out.append(LexiconEntry(
                    term: item.term,
                    aliases: item.aliases,
                    category: .project,
                    weight: item.weight,
                    domains: [pack.primaryDomain],
                    source: .domainPack
                ))
            }
        }
        return out
    }

    private static let vibeCodingTerms: [DomainPackTerm] = [
        DomainPackTerm("Cursor", aliases: ["卡瑟", "客瑟", "科瑟"], weight: 8),
        DomainPackTerm("Claude", aliases: ["克劳德", "可劳德"], weight: 8),
        DomainPackTerm("Antigravity", aliases: ["反重力"], weight: 8),
        DomainPackTerm("Prompt", aliases: ["普朗特", "提示词"], weight: 8),
        DomainPackTerm("Agent", aliases: ["智能体", "诶准特"], weight: 8),
        DomainPackTerm("MCP", aliases: ["엠CP", "MC P"], weight: 8),
        DomainPackTerm("Worktree", aliases: ["我吹", "工作树", "窝吹"], weight: 8),
        DomainPackTerm("GitHub", aliases: ["给特哈布", "git hub"], weight: 8),
        DomainPackTerm("PR", aliases: ["皮阿", "皮啊"], weight: 7),
        DomainPackTerm("API", aliases: ["A P I"], weight: 8),
        DomainPackTerm("JSON", aliases: ["杰森", "街森"], weight: 8),
        DomainPackTerm("Web App", aliases: ["外部 APP", "外部应用", "微步 APP"], weight: 8),
        DomainPackTerm("Token", aliases: ["偷肯", "托肯"], weight: 8),
        DomainPackTerm("KV Cache", aliases: ["KV 缓存", "K V Cache"], weight: 7),
        DomainPackTerm("线程", aliases: ["县城", "现成", "限程"], weight: 8),
        DomainPackTerm("鉴权", aliases: ["健权", "建权", "见权"], weight: 7),
        DomainPackTerm("钩子", aliases: ["勾子"], weight: 6),
        DomainPackTerm("回滚", aliases: ["回管", "回归"], weight: 7),
        DomainPackTerm("灰度", aliases: ["灰读", "灰渡"], weight: 7),
        DomainPackTerm("埋点", aliases: ["买点", "麦点"], weight: 7),
        DomainPackTerm("重构", aliases: ["重购", "重够"], weight: 7),
        DomainPackTerm("Swift", aliases: ["思威夫特", "斯威夫特"], weight: 7),
        DomainPackTerm("SwiftUI", aliases: ["Swift UI"], weight: 7),
        DomainPackTerm("TypeScript", aliases: ["TS"], weight: 7),
        DomainPackTerm("Python", aliases: ["派森", "拍森"], weight: 7),
        DomainPackTerm("React", aliases: ["瑞爱克特"], weight: 7),
        DomainPackTerm("Next.js", aliases: ["NextJS", "Next JS"], weight: 7),
        DomainPackTerm("Tailwind", aliases: ["太文德", "泰文德"], weight: 6),
        DomainPackTerm("Docker", aliases: ["道客", "多克"], weight: 7),
        DomainPackTerm("SQLite", aliases: ["SQL Lite"], weight: 7),
        DomainPackTerm("Supabase", aliases: ["苏帕贝斯", "super base"], weight: 7),
        DomainPackTerm("Vercel", aliases: ["沃塞尔", "维塞尔"], weight: 7),
        DomainPackTerm("Cloudflare", aliases: ["克劳德弗莱尔"], weight: 7),
        DomainPackTerm("WebSocket", aliases: ["web socket"], weight: 7),
        DomainPackTerm("SSE", aliases: ["S S E"], weight: 7),
        DomainPackTerm("CLI", aliases: ["C L I"], weight: 7),
        DomainPackTerm("SDK", aliases: ["S D K"], weight: 7),
        DomainPackTerm("OAuth", aliases: ["欧奥斯"], weight: 7),
        DomainPackTerm("JWT", aliases: ["J W T"], weight: 7),
        DomainPackTerm("CI/CD", aliases: ["CICD", "CI CD"], weight: 7),
        DomainPackTerm("Skill", aliases: ["思给欧"], weight: 7),
        DomainPackTerm("Markdown", aliases: ["马克当", "mark down"], weight: 6),
        DomainPackTerm("Xcode", aliases: ["X code"], weight: 7),
        DomainPackTerm("DMG", aliases: ["D M G"], weight: 7),
        DomainPackTerm("Vibe Coding", aliases: ["vibe coding", "外布口丁"], weight: 8),
        DomainPackTerm("DeepSeek", aliases: ["迪普西克", "deep seek"], weight: 8),
        DomainPackTerm("Gemini", aliases: ["杰米尼", "吉米尼"], weight: 8),
        DomainPackTerm("OpenAI", aliases: ["open ai"], weight: 8),
        DomainPackTerm("Codex", aliases: ["口代克斯", "科代克斯"], weight: 7),
        DomainPackTerm("Refactor", aliases: [], weight: 6),
        DomainPackTerm("Pipeline", aliases: ["拍普莱恩"], weight: 6),
        DomainPackTerm("Latency", aliases: [], weight: 6),
        DomainPackTerm("TTFT", aliases: ["T T F T"], weight: 7),
        DomainPackTerm("ASR", aliases: ["A S R"], weight: 8),
        DomainPackTerm("LLM", aliases: ["L L M"], weight: 8),
        DomainPackTerm("RAG", aliases: ["R A G"], weight: 7)
    ]

    private static let productGrowthTerms: [DomainPackTerm] = [
        DomainPackTerm("PRD", aliases: ["P R D", "皮阿迪"], weight: 8),
        DomainPackTerm("MVP", aliases: ["M V P"], weight: 8),
        DomainPackTerm("PMF", aliases: ["P M F"], weight: 8),
        DomainPackTerm("ROI", aliases: ["R O I"], weight: 8),
        DomainPackTerm("DAU", aliases: ["D A U"], weight: 7),
        DomainPackTerm("MAU", aliases: ["M A U"], weight: 7),
        DomainPackTerm("LTV", aliases: ["L T V"], weight: 7),
        DomainPackTerm("CAC", aliases: ["C A C"], weight: 7),
        DomainPackTerm("SEO", aliases: ["Su", "S E O", "艾斯一欧"], weight: 8),
        DomainPackTerm("GEO", aliases: ["G E O"], weight: 7),
        DomainPackTerm("留存", aliases: ["流存", "刘存"], weight: 8),
        DomainPackTerm("漏斗", aliases: ["楼斗", "露斗"], weight: 7),
        DomainPackTerm("埋点", aliases: ["买点"], weight: 8),
        DomainPackTerm("灰度", aliases: ["灰读"], weight: 8),
        DomainPackTerm("复盘", aliases: ["副盘", "付盘"], weight: 7),
        DomainPackTerm("排期", aliases: ["牌期", "拍期"], weight: 7),
        DomainPackTerm("触达", aliases: ["初达", "出达"], weight: 7),
        DomainPackTerm("冷启动", aliases: ["冷气动"], weight: 7),
        DomainPackTerm("工作流", aliases: ["工作留"], weight: 7),
        DomainPackTerm("交互", aliases: ["交户", "胶户"], weight: 7),
        DomainPackTerm("界面", aliases: ["市面", "节面"], weight: 7),
        DomainPackTerm("Figma", aliases: ["飞格玛", "菲格玛"], weight: 7),
        DomainPackTerm("Notion", aliases: ["诺神", "闹神"], weight: 7),
        DomainPackTerm("Obsidian", aliases: ["黑曜石", "欧布西迪安"], weight: 7),
        DomainPackTerm("Linear", aliases: ["丽妮尔"], weight: 6),
        DomainPackTerm("A/B Test", aliases: ["AB测试", "AB test"], weight: 7),
        DomainPackTerm("SLA", aliases: ["S L A"], weight: 7),
        DomainPackTerm("OKR", aliases: ["O K R"], weight: 7),
        DomainPackTerm("KPI", aliases: ["K P I"], weight: 7),
        DomainPackTerm("转化率", aliases: ["专化率"], weight: 7),
        DomainPackTerm("获客", aliases: ["货客", "活客"], weight: 7),
        DomainPackTerm("颗粒度", aliases: ["科力度"], weight: 6),
        DomainPackTerm("闭环", aliases: ["必环", "避环"], weight: 7),
        DomainPackTerm("心智", aliases: ["新智", "薪智"], weight: 7),
        DomainPackTerm("场景", aliases: ["现成", "场境"], weight: 8),
        DomainPackTerm("Onboarding", aliases: ["安博丁"], weight: 7)
    ]

    private static let businessFinanceTerms: [DomainPackTerm] = [
        DomainPackTerm("SaaS", aliases: ["萨斯", "撒斯"], weight: 8),
        DomainPackTerm("ARR", aliases: ["A R R"], weight: 8),
        DomainPackTerm("MRR", aliases: ["M R R"], weight: 8),
        DomainPackTerm("GMV", aliases: ["G M V"], weight: 8),
        DomainPackTerm("EBITDA", aliases: ["伊比特达"], weight: 7),
        DomainPackTerm("IPO", aliases: ["I P O"], weight: 7),
        DomainPackTerm("PE", aliases: ["P E"], weight: 7),
        DomainPackTerm("VC", aliases: ["V C"], weight: 7),
        DomainPackTerm("毛利率", aliases: ["猫利率"], weight: 7),
        DomainPackTerm("净利率", aliases: ["静利率"], weight: 7),
        DomainPackTerm("现金流", aliases: ["现今流"], weight: 7),
        DomainPackTerm("估值", aliases: ["故值", "古值"], weight: 7),
        DomainPackTerm("财报", aliases: ["才报", "菜报"], weight: 7),
        DomainPackTerm("研报", aliases: ["言报", "延报"], weight: 7),
        DomainPackTerm("纳斯达克", aliases: ["那斯达克"], weight: 7),
        DomainPackTerm("标普", aliases: ["表普"], weight: 7),
        DomainPackTerm("流动性", aliases: ["留动性"], weight: 7),
        DomainPackTerm("基本面", aliases: ["基笨面"], weight: 7),
        DomainPackTerm("护城河", aliases: ["户城河"], weight: 7),
        DomainPackTerm("复利", aliases: ["副利", "付利"], weight: 7),
        DomainPackTerm("杠杆", aliases: ["刚杆"], weight: 7),
        DomainPackTerm("对冲", aliases: ["队冲"], weight: 7),
        DomainPackTerm("回撤", aliases: ["回测", "回彻"], weight: 7),
        DomainPackTerm("分红", aliases: ["分洪"], weight: 6),
        DomainPackTerm("算力", aliases: ["蒜力"], weight: 7),
        DomainPackTerm("合规", aliases: ["合归"], weight: 7),
        DomainPackTerm("风控", aliases: ["封控"], weight: 7),
        DomainPackTerm("尽调", aliases: ["进调", "近调"], weight: 7)
    ]

    private static let dailySocialTerms: [DomainPackTerm] = [
        DomainPackTerm("小红书", aliases: ["小洪书"], weight: 7),
        DomainPackTerm("公众号", aliases: ["工众号"], weight: 7),
        DomainPackTerm("视频号", aliases: ["视屏号"], weight: 7),
        DomainPackTerm("朋友圈", aliases: ["碰友圈"], weight: 6),
        DomainPackTerm("飞书", aliases: ["非书", "肥书"], weight: 7),
        DomainPackTerm("钉钉", aliases: ["定定"], weight: 6),
        DomainPackTerm("会议室", aliases: ["会意室"], weight: 6),
        DomainPackTerm("拉群", aliases: ["拉裙"], weight: 7),
        DomainPackTerm("对齐", aliases: ["队齐"], weight: 7),
        DomainPackTerm("同步", aliases: ["同部", "铜步"], weight: 7),
        DomainPackTerm("发版", aliases: ["发板", "法版"], weight: 7),
        DomainPackTerm("上线", aliases: ["商线"], weight: 7),
        DomainPackTerm("排班", aliases: ["牌班"], weight: 6),
        DomainPackTerm("报销", aliases: ["包销"], weight: 6),
        DomainPackTerm("出差", aliases: ["出叉"], weight: 6),
        DomainPackTerm("高铁", aliases: ["高贴"], weight: 6),
        DomainPackTerm("外卖", aliases: ["外麦"], weight: 6),
        DomainPackTerm("咖啡", aliases: ["卡菲"], weight: 6),
        DomainPackTerm("周会", aliases: ["周回"], weight: 6),
        DomainPackTerm("晨会", aliases: ["陈会"], weight: 6)
    ]
}

/// Candidate term surfaced from local history mining for optional 1-click user review.
public struct DiscoveredTermCandidate: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var term: String
    public var aliases: [String]
    public var domain: SceneDomain
    public var frequency: Int
    public var distinctDays: Int
    public var rescueCount: Int
    public var confidence: Double
    public var sampleApp: String
    public var discoveredAt: Date

    public init(
        id: UUID = UUID(),
        term: String,
        aliases: [String] = [],
        domain: SceneDomain,
        frequency: Int,
        distinctDays: Int,
        rescueCount: Int = 0,
        confidence: Double,
        sampleApp: String = "",
        discoveredAt: Date = Date()
    ) {
        self.id = id
        self.term = term
        self.aliases = aliases
        self.domain = domain
        self.frequency = frequency
        self.distinctDays = distinctDays
        self.rescueCount = rescueCount
        self.confidence = confidence
        self.sampleApp = sampleApp
        self.discoveredAt = discoveredAt
    }
}

public struct DomainUsageStat: Identifiable, Codable, Equatable, Sendable {
    public var id: String { domain.rawValue }
    public var domain: SceneDomain
    public var recordCount: Int
    public var characterCount: Int
    public var share: Double
    public var topApps: [String]

    public init(
        domain: SceneDomain,
        recordCount: Int,
        characterCount: Int,
        share: Double,
        topApps: [String] = []
    ) {
        self.domain = domain
        self.recordCount = recordCount
        self.characterCount = characterCount
        self.share = share
        self.topApps = topApps
    }
}

/// Aggregated local habit profile computed strictly on-device from historical dictation records.
public struct PersonalHabitProfile: Codable, Equatable, Sendable {
    public var analyzedRecordCount: Int
    public var analyzedCharacterCount: Int
    public var lastAnalyzedAt: Date?
    public var domainStats: [DomainUsageStat]
    public var dominantDomain: SceneDomain
    public var autoPromotedCount: Int
    public var rescuedTermCount: Int
    public var recommendedPacks: [DomainPackID]

    public static let empty = PersonalHabitProfile(
        analyzedRecordCount: 0,
        analyzedCharacterCount: 0,
        lastAnalyzedAt: nil,
        domainStats: [],
        dominantDomain: .general,
        autoPromotedCount: 0,
        rescuedTermCount: 0,
        recommendedPacks: []
    )

    public init(
        analyzedRecordCount: Int,
        analyzedCharacterCount: Int,
        lastAnalyzedAt: Date?,
        domainStats: [DomainUsageStat],
        dominantDomain: SceneDomain,
        autoPromotedCount: Int,
        rescuedTermCount: Int,
        recommendedPacks: [DomainPackID]
    ) {
        self.analyzedRecordCount = analyzedRecordCount
        self.analyzedCharacterCount = analyzedCharacterCount
        self.lastAnalyzedAt = lastAnalyzedAt
        self.domainStats = domainStats
        self.dominantDomain = dominantDomain
        self.autoPromotedCount = autoPromotedCount
        self.rescuedTermCount = rescuedTermCount
        self.recommendedPacks = recommendedPacks
    }
}

/// User-facing controls for "场景增强/习惯学习" (5 clean human-level controls, embedded in `LLMConfig`).
public struct PersonalizationConfig: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var enableHabitLearning: Bool
    public var enabledDomainPacks: [DomainPackID]
    public var hasAutoSeededPacks: Bool
    public var enableLiveScreenContext: Bool
    public var privacyExcludedBundleIDs: [String]
    public var sceneStyleOverrides: [String: String]
    public var enableSearchBoxCompactMode: Bool
    public var allowClipboardContextHint: Bool

    public static let `default` = PersonalizationConfig()

    public init(
        isEnabled: Bool = true,
        enableHabitLearning: Bool = true,
        enabledDomainPacks: [DomainPackID] = [],
        hasAutoSeededPacks: Bool = false,
        enableLiveScreenContext: Bool = true,
        privacyExcludedBundleIDs: [String] = [],
        sceneStyleOverrides: [String: String] = [:],
        enableSearchBoxCompactMode: Bool = true,
        allowClipboardContextHint: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.enableHabitLearning = enableHabitLearning
        self.enabledDomainPacks = enabledDomainPacks
        self.hasAutoSeededPacks = hasAutoSeededPacks
        self.enableLiveScreenContext = enableLiveScreenContext
        self.privacyExcludedBundleIDs = privacyExcludedBundleIDs
        self.sceneStyleOverrides = sceneStyleOverrides
        self.enableSearchBoxCompactMode = enableSearchBoxCompactMode
        self.allowClipboardContextHint = allowClipboardContextHint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = (try? c.decode(Bool.self, forKey: .isEnabled)) ?? true
        self.enableHabitLearning = (try? c.decode(Bool.self, forKey: .enableHabitLearning)) ?? true
        self.enabledDomainPacks = (try? c.decode([DomainPackID].self, forKey: .enabledDomainPacks)) ?? []
        self.hasAutoSeededPacks = (try? c.decode(Bool.self, forKey: .hasAutoSeededPacks)) ?? false
        self.enableLiveScreenContext = (try? c.decode(Bool.self, forKey: .enableLiveScreenContext)) ?? true
        self.privacyExcludedBundleIDs = (try? c.decode([String].self, forKey: .privacyExcludedBundleIDs)) ?? []
        self.sceneStyleOverrides = (try? c.decode([String: String].self, forKey: .sceneStyleOverrides)) ?? [:]
        self.enableSearchBoxCompactMode = (try? c.decode(Bool.self, forKey: .enableSearchBoxCompactMode)) ?? true
        self.allowClipboardContextHint = (try? c.decode(Bool.self, forKey: .allowClipboardContextHint)) ?? false
    }

    public func styleOverride(for domain: SceneDomain) -> String {
        let raw = sceneStyleOverrides[domain.rawValue] ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return String(trimmed.prefix(LLMConfig.maxCustomStylePromptLength))
    }

    public mutating func setStyleOverride(_ value: String, for domain: SceneDomain) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            sceneStyleOverrides.removeValue(forKey: domain.rawValue)
        } else {
            sceneStyleOverrides[domain.rawValue] = String(value.prefix(LLMConfig.maxCustomStylePromptLength))
        }
    }

    public mutating func toggleDomainPack(_ pack: DomainPackID) {
        hasAutoSeededPacks = true
        if let idx = enabledDomainPacks.firstIndex(of: pack) {
            enabledDomainPacks.remove(at: idx)
        } else {
            enabledDomainPacks.append(pack)
        }
    }

    public func isPackEnabled(_ pack: DomainPackID) -> Bool {
        enabledDomainPacks.contains(pack)
    }

    public var activeStyleOverrideCount: Int {
        SceneDomain.styleOverridableDomains.filter { !styleOverride(for: $0).isEmpty }.count
    }
}
