import Foundation
import NaturalLanguage

/// 100% On-Device Personal Habit Profiler & History Mining Engine.
/// Mines local `DictationRecord` history to produce:
/// 1. Scene domain usage distribution & recommended domain packs.
/// 2. High-confidence personal high-frequency terms & ASR-miss/LLM-rescue terms (silent auto-promotion).
/// 3. Medium-confidence candidate terms for lightweight 1-click user review.
public enum PersonalHabitProfiler {
    public struct ExistingTermEnrichment: Sendable {
        public let term: String
        public let aliases: [String]
        public let domain: SceneDomain
        public let frequency: Int
        public let rescueCount: Int
    }

    public struct MiningOutput: Sendable {
        public let profile: PersonalHabitProfile
        public let autoPromotions: [DiscoveredTermCandidate]
        public let pendingCandidates: [DiscoveredTermCandidate]
        public let existingEnrichments: [ExistingTermEnrichment]
    }

    private struct TermAccumulator {
        var canonical: String
        var frequency: Int = 0
        var dayBuckets: Set<Int> = []
        var domainCounts: [SceneDomain: Int] = [:]
        var rescueCount: Int = 0
        var aliases: Set<String> = []
        var isTechOrProperASCII: Bool = false
        var isProperCJKName: Bool = false
        var sampleApp: String = ""
        var latestSeenAt: Date = .distantPast

        var primaryDomain: SceneDomain {
            domainCounts.max(by: { $0.value < $1.value })?.key ?? .general
        }
    }

    private static let asciiEntityRegex: NSRegularExpression? = {
        // Matches:
        // 1. CamelCase identifiers (`PersonalLexiconStore`, `SwiftUI`, `TypeZero`)
        // 2. Dotted/Slashed/Hyphenated tech tokens (`Next.js`, `CI/CD`, `GPT-4o`, `DeepSeek-V3`)
        // 3. Uppercase acronyms (`MCP`, `PRD`, `API`, `ROI`, `SDK`, `JSON`, `TTFT`)
        // 4. Capitalized product/brand names (`Cursor`, `Claude`, `Supabase`, `Docker`, `Figma`)
        let pattern = #"(?<![A-Za-z0-9_])(?:[A-Z][a-z]+[A-Z][A-Za-z0-9]*|[A-Za-z][A-Za-z0-9]{1,12}(?:\.[A-Za-z]{1,6}|/[A-Za-z0-9]{1,6}|-[A-Za-z0-9]{1,8})|[A-Z]{2,10}|[A-Z][a-z]{2,15})(?![A-Za-z0-9_])"#
        return try? NSRegularExpression(pattern: pattern)
    }()

    private static let englishStopWords: Set<String> = [
        "the", "this", "that", "these", "those", "when", "what", "where", "which", "while",
        "with", "from", "into", "over", "after", "before", "under", "about", "there", "their",
        "here", "hello", "thanks", "thank", "please", "sorry", "yes", "okay", "sure", "good",
        "great", "nice", "well", "just", "also", "then", "than", "very", "more", "most", "some",
        "many", "much", "such", "only", "first", "second", "third", "next", "last", "new", "old",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "hey", "yeah", "true", "false", "null", "none", "test", "demo", "todo", "fixme", "note",
        "app", "web", "mac", "ios", "pro", "max", "mini", "plus", "beta", "alpha"
    ]

    private static let cjkStopWords: Set<String> = [
        "我们", "你们", "他们", "她们", "它们", "大家", "自己", "别人", "人家",
        "今天", "明天", "昨天", "现在", "刚才", "马上", "以后", "之前", "时候", "时间",
        "可以", "没有", "不是", "好的", "没问题", "什么", "怎么", "为什么", "应该", "需要",
        "因为", "所以", "但是", "如果", "然后", "不过", "另外", "还有", "而且", "或者",
        "这个", "那个", "这些", "那些", "这样", "那样", "这里", "那里", "一下", "一起",
        "一直", "一定", "一点", "一般", "已经", "还是", "就是", "只是", "知道", "觉得",
        "希望", "看看", "意思", "问题", "地方", "东西", "事情", "工作", "方法", "方式",
        "内容", "部分", "功能", "效果", "体验", "状态", "情况", "结果", "原因", "逻辑",
        "方案", "计划", "流程", "步骤", "系统", "工具", "产品", "用户", "页面", "按钮",
        "支持", "使用", "进行", "处理", "实现", "完成", "开始", "结束", "继续", "修改",
        "优化", "升级", "更新", "发布", "测试", "检查", "确认", "分析", "整理", "准备",
        "比较", "非常", "特别", "主要", "基本", "直接", "自动", "手动", "默认", "当前",
        "本地", "云端", "历史", "记录", "输入", "输出", "数据", "文件", "信息", "消息",
        "对话", "聊天", "沟通", "开会", "讨论", "汇报", "文档", "报告", "需求", "设计",
        "开发", "代码", "模型", "版本", "环境", "配置", "设置", "权限", "隐私", "安全"
    ]

    private static let productSignalKeywords: [String] = [
        "prd", "mvp", "pmf", "roi", "dau", "mau", "埋点", "留存", "漏斗", "灰度", "复盘", "需求", "交互", "figma", "notion"
    ]

    private static let financeSignalKeywords: [String] = [
        "saas", "arr", "mrr", "gmv", "估值", "财报", "毛利率", "现金流", "纳斯达克", "标普", "流动性", "回撤", "分红", "护城河"
    ]

    /// Runs complete on-device habit profiling and dual-tier term mining over local dictation history.
    public static func analyze(
        records: [DictationRecord],
        existingEntries: [LexiconEntry],
        dismissedTerms: Set<String> = [],
        now: Date = Date()
    ) -> MiningOutput {
        guard !records.isEmpty else {
            return MiningOutput(
                profile: .empty,
                autoPromotions: [],
                pendingCandidates: [],
                existingEnrichments: []
            )
        }

        var domainRecordCounts: [SceneDomain: Int] = [:]
        var domainCharCounts: [SceneDomain: Int] = [:]
        var domainAppCounts: [SceneDomain: [String: Int]] = [:]
        var totalChars = 0
        var productKeywordHits = 0
        var financeKeywordHits = 0

        var accumulators: [String: TermAccumulator] = [:]
        let calendar = Calendar.current

        for record in records {
            let domain = record.sceneDomain ?? SceneContextClassifier.classifyDomain(
                bundleID: record.targetBundleID ?? "",
                appName: record.targetAppName,
                windowTitle: "",
                siteHint: record.siteHint ?? ""
            )
            let chars = max(1, record.polishedText.count)
            totalChars += chars
            domainRecordCounts[domain, default: 0] += 1
            domainCharCounts[domain, default: 0] += chars
            let cleanApp = record.targetAppName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanApp.isEmpty {
                domainAppCounts[domain, default: [:]][cleanApp, default: 0] += 1
            }

            let polished = record.polishedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard polished.count >= 2 else { continue }

            let lowerPolished = polished.lowercased()
            if productSignalKeywords.contains(where: { lowerPolished.contains($0) }) {
                productKeywordHits += 1
            }
            if financeSignalKeywords.contains(where: { lowerPolished.contains($0) }) {
                financeKeywordHits += 1
            }

            let dayBucket = Int(calendar.startOfDay(for: record.timestamp).timeIntervalSince1970 / 86_400.0)

            // 1. Extract high-signal ASCII/Tech/Brand tokens from `polishedText`
            let asciiTokens = extractASCIITokens(from: polished)
            var seenInRecord = Set<String>()
            for token in asciiTokens {
                let key = token.lowercased()
                guard seenInRecord.insert(key).inserted else { continue }
                updateAccumulator(
                    &accumulators,
                    key: key,
                    canonical: token,
                    domain: domain,
                    dayBucket: dayBucket,
                    sampleApp: cleanApp,
                    seenAt: record.timestamp,
                    isTechASCII: true,
                    isProperCJK: false
                )
            }

            // 2. Extract CJK named entities (Person / Org / Place) via Apple NaturalLanguage
            let cjkNames = extractCJKNamedEntities(from: polished)
            for name in cjkNames {
                let key = name.lowercased()
                guard seenInRecord.insert(key).inserted else { continue }
                updateAccumulator(
                    &accumulators,
                    key: key,
                    canonical: name,
                    domain: domain,
                    dayBucket: dayBucket,
                    sampleApp: cleanApp,
                    seenAt: record.timestamp,
                    isTechASCII: false,
                    isProperCJK: true
                )
            }

            // 3. ASR-to-LLM Rescue Diff Mining (`rawTranscript` -> `polishedText`)
            let raw = record.rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty && raw != polished && record.mode == .dictate {
                let rescuedPairs = extractRescuedPairs(raw: raw, polished: polished)
                for pair in rescuedPairs {
                    let key = pair.corrected.lowercased()
                    if accumulators[key] == nil {
                        accumulators[key] = TermAccumulator(
                            canonical: pair.corrected,
                            isTechOrProperASCII: !PersonalLexiconStore.containsCJK(pair.corrected),
                            isProperCJKName: PersonalLexiconStore.containsCJK(pair.corrected)
                        )
                    }
                    accumulators[key]?.rescueCount += 1
                    accumulators[key]?.aliases.insert(pair.wrong)
                    accumulators[key]?.dayBuckets.insert(dayBucket)
                    accumulators[key]?.domainCounts[domain, default: 0] += 1
                    if accumulators[key]?.frequency == 0 {
                        accumulators[key]?.frequency = 1
                    }
                    if !cleanApp.isEmpty && (accumulators[key]?.sampleApp.isEmpty ?? true) {
                        accumulators[key]?.sampleApp = cleanApp
                    }
                    if record.timestamp > (accumulators[key]?.latestSeenAt ?? .distantPast) {
                        accumulators[key]?.latestSeenAt = record.timestamp
                    }
                }
            }
        }

        // Build domain usage stats (blended 60% chars + 40% count share)
        let totalRecs = Double(max(1, records.count))
        let totalCh = Double(max(1, totalChars))
        var stats: [DomainUsageStat] = []
        for domain in SceneDomain.allCases {
            let recCount = domainRecordCounts[domain] ?? 0
            let chCount = domainCharCounts[domain] ?? 0
            guard recCount > 0 else { continue }
            let share = 0.6 * (Double(chCount) / totalCh) + 0.4 * (Double(recCount) / totalRecs)
            let topApps = (domainAppCounts[domain] ?? [:])
                .sorted { $0.value > $1.value }
                .prefix(3)
                .map(\.key)
            stats.append(DomainUsageStat(
                domain: domain,
                recordCount: recCount,
                characterCount: chCount,
                share: share,
                topApps: topApps
            ))
        }
        stats.sort { $0.share > $1.share }
        let dominant = stats.first?.domain ?? .general

        // Recommend domain packs based on actual usage profile
        var recommended: [DomainPackID] = []
        if let codingStat = stats.first(where: { $0.domain == .coding }),
           codingStat.share >= 0.18 || codingStat.recordCount >= 8 {
            recommended.append(.vibeCoding)
        }
        if let prodStat = stats.first(where: { $0.domain == .product }),
           prodStat.share >= 0.16 || prodStat.recordCount >= 8 || productKeywordHits >= 4 {
            recommended.append(.productGrowth)
        } else if productKeywordHits >= 5 {
            recommended.append(.productGrowth)
        }
        if financeKeywordHits >= 4 {
            recommended.append(.businessFinance)
        }
        if let chatStat = stats.first(where: { $0.domain == .chat }),
           chatStat.share >= 0.25 || chatStat.recordCount >= 12 {
            recommended.append(.dailySocial)
        }

        // Partition discovered terms into existing-enrichments, silent high-confidence auto-promotions, and medium-confidence pending candidates
        let existingLower = Set(existingEntries.map { $0.term.lowercased() })
        let dismissedLower = Set(dismissedTerms.map { $0.lowercased() })

        var autoPromotions: [DiscoveredTermCandidate] = []
        var pendingCandidates: [DiscoveredTermCandidate] = []
        var existingEnrichments: [ExistingTermEnrichment] = []
        var rescuedTermCount = 0

        for (key, acc) in accumulators {
            if acc.rescueCount > 0 {
                rescuedTermCount += 1
            }
            guard !PersonalLexiconStore.isCommonOrDisposableAutoLearnTerm(acc.canonical),
                  !PersonalLexiconStore.isLikelyIMEPreeditOrBrokenTerm(acc.canonical) else {
                continue
            }

            if existingLower.contains(key) {
                if acc.rescueCount > 0 || !acc.aliases.isEmpty {
                    existingEnrichments.append(ExistingTermEnrichment(
                        term: acc.canonical,
                        aliases: Array(acc.aliases).sorted(),
                        domain: acc.primaryDomain,
                        frequency: acc.frequency,
                        rescueCount: acc.rescueCount
                    ))
                }
                continue
            }

            guard !dismissedLower.contains(key) else { continue }

            let distinctDays = acc.dayBuckets.count
            let isHighConfidence: Bool = {
                if acc.rescueCount >= 2 { return true }
                if acc.isTechOrProperASCII && acc.frequency >= 4 && distinctDays >= 2 { return true }
                if acc.isTechOrProperASCII && acc.frequency >= 6 { return true }
                if acc.isProperCJKName && acc.frequency >= 4 && distinctDays >= 2 { return true }
                if acc.frequency >= 6 && distinctDays >= 3 && acc.canonical.count >= 3 { return true }
                return false
            }()

            let isMediumConfidence: Bool = {
                if acc.rescueCount >= 1 && acc.frequency >= 2 { return true }
                if acc.isTechOrProperASCII && acc.frequency >= 2 { return true }
                if acc.isProperCJKName && acc.frequency >= 3 { return true }
                if acc.frequency >= 4 && distinctDays >= 2 { return true }
                return false
            }()

            guard isHighConfidence || isMediumConfidence else { continue }

            let confidence = min(
                0.99,
                0.35
                    + Double(min(acc.frequency, 10)) * 0.04
                    + Double(min(distinctDays, 5)) * 0.05
                    + Double(min(acc.rescueCount, 3)) * 0.18
                    + (acc.isTechOrProperASCII ? 0.08 : 0.0)
            )

            let candidate = DiscoveredTermCandidate(
                term: acc.canonical,
                aliases: Array(acc.aliases).sorted(),
                domain: acc.primaryDomain,
                frequency: acc.frequency,
                distinctDays: distinctDays,
                rescueCount: acc.rescueCount,
                confidence: confidence,
                sampleApp: acc.sampleApp,
                discoveredAt: now
            )

            if isHighConfidence {
                autoPromotions.append(candidate)
            } else {
                pendingCandidates.append(candidate)
            }
        }

        autoPromotions.sort {
            if $0.rescueCount != $1.rescueCount { return $0.rescueCount > $1.rescueCount }
            if $0.confidence != $1.confidence { return $0.confidence > $1.confidence }
            return $0.frequency > $1.frequency
        }
        pendingCandidates.sort {
            if $0.rescueCount != $1.rescueCount { return $0.rescueCount > $1.rescueCount }
            if $0.confidence != $1.confidence { return $0.confidence > $1.confidence }
            return $0.frequency > $1.frequency
        }

        let cappedAuto = Array(autoPromotions.prefix(30))
        let cappedPending = Array(pendingCandidates.prefix(20))

        let profile = PersonalHabitProfile(
            analyzedRecordCount: records.count,
            analyzedCharacterCount: totalChars,
            lastAnalyzedAt: now,
            domainStats: stats,
            dominantDomain: dominant,
            autoPromotedCount: cappedAuto.count,
            rescuedTermCount: rescuedTermCount,
            recommendedPacks: recommended
        )

        return MiningOutput(
            profile: profile,
            autoPromotions: cappedAuto,
            pendingCandidates: cappedPending,
            existingEnrichments: existingEnrichments
        )
    }

    /// Extracts phonetic-validated `(wrong -> corrected)` ASR-miss/LLM-rescue pairs from a single utterance.
    /// Shared by L1 real-time learning and L2/L3 batch history mining.
    public static func extractRescuedPairs(raw: String, polished: String) -> [(wrong: String, corrected: String)] {
        let cleanRaw = stripLightweightPunctuation(raw)
        let cleanPolished = stripLightweightPunctuation(polished)
        guard cleanRaw.count >= 4, cleanPolished.count >= 4, cleanRaw != cleanPolished else {
            return []
        }
        // Only compare utterances of reasonably similar length (skip heavy structural rewrites)
        let ratio = Double(cleanPolished.count) / Double(max(1, cleanRaw.count))
        guard ratio >= 0.68 && ratio <= 1.32 else { return [] }

        let a = Array(cleanRaw)
        let b = Array(cleanPolished)
        var prefix = 0
        let minLen = min(a.count, b.count)
        while prefix < minLen && a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (minLen - prefix) && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        guard (prefix + suffix) >= max(2, Int(Double(minLen) * 0.50)) else {
            return []
        }

        let rawSlice = String(a[prefix..<(a.count - suffix)]).trimmingCharacters(in: .whitespacesAndNewlines)
        let polSlice = String(b[prefix..<(b.count - suffix)]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard rawSlice.count >= 2, rawSlice.count <= 10,
              polSlice.count >= 2, polSlice.count <= 18,
              rawSlice != polSlice else {
            return []
        }

        let sentenceHasCJK = PersonalLexiconStore.containsCJK(polished)
        guard PersonalLexiconStore.isValidAutoLearnPair(wrong: rawSlice, corrected: polSlice, sentenceHasCJK: sentenceHasCJK) else {
            return []
        }
        return [(rawSlice, polSlice)]
    }

    private static func stripLightweightPunctuation(_ text: String) -> String {
        let removeSet = CharacterSet(charactersIn: "，。！？；：、,.!?;: \n\r\t\"'“”‘’()（）")
        return String(text.unicodeScalars.filter { !removeSet.contains($0) })
    }

    private static func updateAccumulator(
        _ map: inout [String: TermAccumulator],
        key: String,
        canonical: String,
        domain: SceneDomain,
        dayBucket: Int,
        sampleApp: String,
        seenAt: Date,
        isTechASCII: Bool,
        isProperCJK: Bool
    ) {
        if var existing = map[key] {
            existing.frequency += 1
            existing.dayBuckets.insert(dayBucket)
            existing.domainCounts[domain, default: 0] += 1
            if isTechASCII { existing.isTechOrProperASCII = true }
            if isProperCJK { existing.isProperCJKName = true }
            // Prefer mixed-case / CamelCase canonical spelling over all-lowercase
            if canonical.contains(where: \.isUppercase) && !existing.canonical.contains(where: \.isUppercase) {
                existing.canonical = canonical
            }
            if existing.sampleApp.isEmpty && !sampleApp.isEmpty {
                existing.sampleApp = sampleApp
            }
            if seenAt > existing.latestSeenAt {
                existing.latestSeenAt = seenAt
            }
            map[key] = existing
        } else {
            var acc = TermAccumulator(
                canonical: canonical,
                frequency: 1,
                dayBuckets: [dayBucket],
                domainCounts: [domain: 1],
                rescueCount: 0,
                aliases: [],
                isTechOrProperASCII: isTechASCII,
                isProperCJKName: isProperCJK,
                sampleApp: sampleApp,
                latestSeenAt: seenAt
            )
            acc.dayBuckets.insert(dayBucket)
            map[key] = acc
        }
    }

    private static func extractASCIITokens(from text: String) -> [String] {
        guard let regex = asciiEntityRegex else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var out: [String] = []
        for match in regex.matches(in: text, range: nsRange).prefix(40) {
            guard let r = Range(match.range, in: text) else { continue }
            let token = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".-/"))
            guard token.count >= 2, token.count <= 24 else { continue }
            let lower = token.lowercased()
            guard !englishStopWords.contains(lower),
                  !PersonalLexiconStore.isCommonOrDisposableAutoLearnTerm(token) else { continue }
            // Reject single-word sentence-initial capitalized plain English words when text is pure English
            if !PersonalLexiconStore.containsCJK(text) && match.range.location == 0 && !token.dropFirst().contains(where: \.isUppercase) && !token.contains(".") && !token.contains("/") {
                continue
            }
            out.append(token)
        }
        return out
    }

    private static func extractCJKNamedEntities(from text: String) -> [String] {
        guard PersonalLexiconStore.containsCJK(text), text.count <= 800 else { return [] }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found: [String] = []
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options) { tag, range in
            guard let tag, tag == .personalName || tag == .organizationName || tag == .placeName else {
                return true
            }
            let token = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard token.count >= 2, token.count <= 6,
                  PersonalLexiconStore.containsCJK(token),
                  !cjkStopWords.contains(token),
                  !PersonalLexiconStore.isCommonOrDisposableAutoLearnTerm(token) else {
                return true
            }
            found.append(token)
            return found.count < 12
        }
        return found
    }
}
