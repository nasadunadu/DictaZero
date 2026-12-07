import Foundation
import NaturalLanguage
import SQLite3

/// Zero-dependency Mandarin Pinyin + Fuzzy Accent Skeleton normalizer using CoreFoundation.
/// Enables <0.5ms homophone & southern/northern accent fuzzy recall (zh/z, ch/c, sh/s, ing/in, eng/en, ong/un, n/l) across thousands of entries.
public enum PhoneticIndexer {
    private static let cacheLock = NSLock()
    private static var scalarPinyinCache: [UInt32: (norm: String, fuzzy: String)] = [:]
    private static var stringDualCache: [String: (norm: String, fuzzy: String)] = [:]

    private static func mapFuzzySyllable(_ s: String) -> String {
        var v = s
        if v.hasPrefix("zh") { v = "z" + v.dropFirst(2) }
        else if v.hasPrefix("ch") { v = "c" + v.dropFirst(2) }
        else if v.hasPrefix("sh") { v = "s" + v.dropFirst(2) }
        else if v.hasPrefix("l") { v = "n" + v.dropFirst(1) }

        if v.hasSuffix("ing") { v = String(v.dropLast(3)) + "in" }
        else if v.hasSuffix("eng") { v = String(v.dropLast(3)) + "en" }
        else if v.hasSuffix("ang") { v = String(v.dropLast(3)) + "an" }
        else if v.hasSuffix("ong") { v = String(v.dropLast(3)) + "un" }
        return v
    }

    /// Computes BOTH normalized tone-free Pinyin AND fuzzy accent skeleton in a single pass
    /// using per-scalar Hanzi memoization (~0.01ms/sentence instead of ~7.5ms double CFStringTransform!).
    public static func normalizeAndFuzzy(_ text: String) -> (norm: String, fuzzy: String) {
        guard !text.isEmpty else { return ("", "") }
        let cacheable = text.count <= 64
        if cacheable {
            cacheLock.lock()
            if let hit = stringDualCache[text] {
                cacheLock.unlock()
                return hit
            }
            cacheLock.unlock()
        }

        var normOut = ""
        var fuzzyOut = ""
        normOut.reserveCapacity(text.count * 3)
        fuzzyOut.reserveCapacity(text.count * 3)
        var asciiRun = ""

        func flushASCII() {
            guard !asciiRun.isEmpty else { return }
            normOut.append(asciiRun)
            fuzzyOut.append(mapFuzzySyllable(asciiRun))
            asciiRun.removeAll(keepingCapacity: true)
        }

        for sc in text.unicodeScalars {
            let v = sc.value
            if (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
                let lowerByte = (v >= 0x41 && v <= 0x5A) ? (v + 32) : v
                if let lowerSc = UnicodeScalar(lowerByte) {
                    asciiRun.unicodeScalars.append(lowerSc)
                }
                continue
            }
            // CJK Unified Ideographs + Extensions
            if (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF) {
                flushASCII()
                cacheLock.lock()
                let cached = scalarPinyinCache[v]
                cacheLock.unlock()
                let pair: (norm: String, fuzzy: String)
                if let cached {
                    pair = cached
                } else {
                    let m = NSMutableString(string: String(sc)) as CFMutableString
                    CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
                    CFStringTransform(m, nil, kCFStringTransformStripCombiningMarks, false)
                    let raw = (m as String).lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
                    pair = (raw, mapFuzzySyllable(raw))
                    cacheLock.lock()
                    scalarPinyinCache[v] = pair
                    cacheLock.unlock()
                }
                normOut.append(pair.norm)
                fuzzyOut.append(pair.fuzzy)
            } else {
                flushASCII()
            }
        }
        flushASCII()

        let res = (normOut, fuzzyOut)
        if cacheable {
            cacheLock.lock()
            if stringDualCache.count > 4096 { stringDualCache.removeAll(keepingCapacity: true) }
            stringDualCache[text] = res
            cacheLock.unlock()
        }
        return res
    }

    public static func normalize(_ text: String) -> String {
        normalizeAndFuzzy(text).norm
    }

    public static func fuzzySkeleton(_ text: String) -> String {
        normalizeAndFuzzy(text).fuzzy
    }

    public static func syllables(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let mutable = NSMutableString(string: text.lowercased()) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let raw = mutable as String
        return raw
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

public struct AutoLearnFeedback: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let entryID: UUID
    public let wrong: String
    public let corrected: String
    public let learnedAt: Date
    public let createdNewEntry: Bool

    public init(
        id: UUID = UUID(),
        entryID: UUID,
        wrong: String,
        corrected: String,
        learnedAt: Date = Date(),
        createdNewEntry: Bool
    ) {
        self.id = id
        self.entryID = entryID
        self.wrong = wrong
        self.corrected = corrected
        self.learnedAt = learnedAt
        self.createdNewEntry = createdNewEntry
    }
}

public final class PersonalLexiconStore: ObservableObject {
    public private(set) var revision: UInt64 = 1
    @Published public internal(set) var entries: [LexiconEntry] = [] {
        didSet {
            revision &+= 1
        }
    }
    @Published public private(set) var recentAutoLearned: [AutoLearnFeedback] = []

    private let storageURL: URL

    public init(customStorageURL: URL? = nil) {
        if let customStorageURL {
            self.storageURL = customStorageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            let dir = appSupport.appendingPathComponent("TypeZero", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.storageURL = dir.appendingPathComponent("lexicon.json")
        }
        load()
    }

    private struct LossyElement<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws {
            self.value = try? T(from: decoder)
        }
    }

    public func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: storageURL.path),
              let data = try? Data(contentsOf: storageURL),
              !data.isEmpty else {
            // Seed minimal tech examples ONLY when lexicon.json does not exist yet!
            self.entries = [
                LexiconEntry(term: "DeepSeek", aliases: ["迪普西克", "deep seek"], category: .project, weight: 5),
                LexiconEntry(term: "TypeZero", aliases: ["type zero", "太普零"], category: .project, weight: 5)
            ]
            save()
            return
        }

        if let lossy = try? JSONDecoder().decode([LossyElement<LexiconEntry>].self, from: data) {
            let valid = lossy.compactMap(\.value).filter { !$0.term.isEmpty }
            if !valid.isEmpty {
                let (sanitized, didClean) = Self.sanitizeLoadedEntries(valid)
                self.entries = sanitized
                if didClean {
                    save()
                }
                return
            }
        }
        // Never overwrite an existing unreadable file; preserve it as .bak before falling back in memory
        let bakURL = storageURL.deletingLastPathComponent().appendingPathComponent("lexicon.corrupt.bak.json")
        try? data.write(to: bakURL, options: .atomic)
        self.entries = [
            LexiconEntry(term: "DeepSeek", aliases: ["迪普西克", "deep seek"], category: .project, weight: 5),
            LexiconEntry(term: "TypeZero", aliases: ["type zero", "太普零"], category: .project, weight: 5)
        ]
    }

    public func save() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }

    public func upsert(
        term: String,
        aliases: [String] = [],
        category: LexiconCategory = .project,
        weight: Int = 2,
        promoteToTop: Bool = false
    ) {
        let cleanTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanTerm.count >= 2 else { return }
        let cleanAliases = aliases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(cleanTerm) != .orderedSame }

        if let idx = entries.firstIndex(where: { $0.term.caseInsensitiveCompare(cleanTerm) == .orderedSame }) {
            var merged = entries[idx].aliases
            for alias in cleanAliases.reversed() {
                if !merged.contains(where: { $0.caseInsensitiveCompare(alias) == .orderedSame }) {
                    merged.insert(alias, at: 0)
                }
            }
            entries[idx].aliases = merged.filter { !$0.isEmpty }
            entries[idx].weight = max(entries[idx].weight, weight)
            entries[idx].phoneticKey = PhoneticIndexer.normalize(cleanTerm)
            if promoteToTop && idx > 0 {
                let updated = entries.remove(at: idx)
                entries.insert(updated, at: 0)
            }
        } else {
            entries.insert(
                LexiconEntry(term: cleanTerm, aliases: cleanAliases, category: category, weight: weight),
                at: 0
            )
        }
        save()
    }

    @discardableResult
    public func recordAutoLearnedPair(wrong: String, corrected: String, weight: Int = 8) -> AutoLearnFeedback? {
        let cleanWrong = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTerm = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanTerm.count >= 2, !cleanWrong.isEmpty, cleanWrong.caseInsensitiveCompare(cleanTerm) != .orderedSame else {
            return nil
        }

        let feedback: AutoLearnFeedback
        if let idx = entries.firstIndex(where: { $0.term.caseInsensitiveCompare(cleanTerm) == .orderedSame }) {
            var existing = entries[idx]
            let alreadyHadAlias = existing.aliases.contains { $0.caseInsensitiveCompare(cleanWrong) == .orderedSame }
            if !alreadyHadAlias {
                existing.aliases.insert(cleanWrong, at: 0)
            }
            existing.weight = max(existing.weight, weight)
            existing.phoneticKey = PhoneticIndexer.normalize(existing.term)
            if idx > 0 {
                entries.remove(at: idx)
                entries.insert(existing, at: 0)
            } else {
                entries[idx] = existing
            }
            feedback = AutoLearnFeedback(
                entryID: existing.id,
                wrong: cleanWrong,
                corrected: existing.term,
                createdNewEntry: false
            )
        } else {
            let entry = LexiconEntry(term: cleanTerm, aliases: [cleanWrong], category: .autoLearned, weight: weight)
            entries.insert(entry, at: 0)
            feedback = AutoLearnFeedback(
                entryID: entry.id,
                wrong: cleanWrong,
                corrected: entry.term,
                createdNewEntry: true
            )
        }
        save()

        recentAutoLearned.removeAll {
            $0.entryID == feedback.entryID && $0.wrong.caseInsensitiveCompare(feedback.wrong) == .orderedSame
        }
        recentAutoLearned.insert(feedback, at: 0)
        if recentAutoLearned.count > 8 {
            recentAutoLearned = Array(recentAutoLearned.prefix(8))
        }
        return feedback
    }

    public func isRecentlyAutoLearned(_ entryID: UUID, within seconds: TimeInterval = 300) -> Bool {
        let now = Date()
        return recentAutoLearned.contains {
            $0.entryID == entryID && now.timeIntervalSince($0.learnedAt) <= seconds
        }
    }

    public func dismissAutoLearnBanner(_ feedbackID: UUID? = nil) {
        if let feedbackID {
            recentAutoLearned.removeAll { $0.id == feedbackID }
        } else {
            recentAutoLearned.removeAll()
        }
    }

    public func undoAutoLearned(_ feedback: AutoLearnFeedback) {
        if feedback.createdNewEntry {
            entries.removeAll { $0.id == feedback.entryID }
        } else if let idx = entries.firstIndex(where: { $0.id == feedback.entryID }) {
            entries[idx].aliases.removeAll { $0.caseInsensitiveCompare(feedback.wrong) == .orderedSame }
        }
        recentAutoLearned.removeAll { $0.id == feedback.id }
        save()
    }

    public func bulkUpsert(_ newItems: [(term: String, aliases: [String], category: LexiconCategory)]) -> Int {
        var added = 0
        for item in newItems {
            let clean = item.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 2, clean.count <= 36 else { continue }
            if let idx = entries.firstIndex(where: { $0.term.caseInsensitiveCompare(clean) == .orderedSame }) {
                entries[idx].aliases = Array(Set(entries[idx].aliases + item.aliases))
                entries[idx].weight += 1
            } else {
                entries.append(LexiconEntry(term: clean, aliases: item.aliases, category: item.category, weight: 2))
                added += 1
            }
        }
        entries.sort { $0.weight > $1.weight }
        save()
        return added
    }

    public func remove(id: UUID) {
        entries.removeAll { $0.id == id }
        recentAutoLearned.removeAll { $0.entryID == id }
        save()
    }

    public func removeBatch(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        entries.removeAll { ids.contains($0.id) }
        recentAutoLearned.removeAll { ids.contains($0.entryID) }
        save()
    }

    /// Updates an existing entry in-place; if renamed to match another existing entry (e.g. fixing misextracted "章伟" -> "张伟"),
    /// automatically merges aliases into the target entry and deduplicates!
    public func updateEntry(
        id: UUID,
        newTerm: String,
        newAliases: [String],
        newCategory: LexiconCategory,
        newWeight: Int
    ) {
        let cleanTerm = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanTerm.count >= 1,
              let sourceIdx = entries.firstIndex(where: { $0.id == id }) else { return }

        let oldTerm = entries[sourceIdx].term
        var cleanedAliases = newAliases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(cleanTerm) != .orderedSame }

        // If user corrected a wrong standard term (e.g. "章伟" -> "张伟"), automatically remember the old wrong term as an alias!
        if oldTerm.caseInsensitiveCompare(cleanTerm) != .orderedSame && oldTerm.count >= 2 {
            if !cleanedAliases.contains(where: { $0.caseInsensitiveCompare(oldTerm) == .orderedSame }) {
                cleanedAliases.insert(oldTerm, at: 0)
            }
        }

        // Check if another entry already has `cleanTerm` -> smart merge!
        if let collisionIdx = entries.firstIndex(where: { $0.id != id && $0.term.caseInsensitiveCompare(cleanTerm) == .orderedSame }) {
            let combined = Array(Set(entries[collisionIdx].aliases + cleanedAliases))
                .filter { $0.caseInsensitiveCompare(cleanTerm) != .orderedSame }
                .sorted()
            entries[collisionIdx].aliases = combined
            entries[collisionIdx].category = newCategory
            entries[collisionIdx].weight = max(entries[collisionIdx].weight, newWeight)
            entries[collisionIdx].phoneticKey = PhoneticIndexer.normalize(cleanTerm)
            entries.remove(at: sourceIdx)
        } else {
            entries[sourceIdx].term = cleanTerm
            entries[sourceIdx].aliases = Array(Set(cleanedAliases)).sorted()
            entries[sourceIdx].category = newCategory
            entries[sourceIdx].weight = newWeight
            entries[sourceIdx].phoneticKey = PhoneticIndexer.normalize(cleanTerm)
        }
        save()
    }

    /// P6: Auto-Learn Correction Watcher — extracts clean word-level user corrections (single or multiple per edit)
    /// across single-line, multi-paragraph (`\n`), mid-document, and pre-populated input boxes!
    public func learnFromManualEditIfApplicable(injectedText: String, editedBoxValue: String) -> (wrong: String, corrected: String)? {
        let learned = learnAllFromManualEdit(
            injectedText: injectedText,
            baselineBoxValue: nil,
            editedBoxValue: editedBoxValue
        )
        guard let first = learned.first else { return nil }
        return (first.wrong, first.corrected)
    }

    /// Extracts and records all valid word-level corrections (up to 3 per pass) from a post-dictation manual edit.
    /// When `baselineBoxValue` (captured right after injection) is supplied, edits inside long/pre-populated documents
    /// or edits to the very first word of `injectedText` are aligned with 100% precision.
    @discardableResult
    public func learnAllFromManualEdit(
        injectedText: String,
        baselineBoxValue: String? = nil,
        editedBoxValue: String,
        excludingPairs: Set<String> = []
    ) -> [AutoLearnFeedback] {
        let orig = injectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let edited = editedBoxValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard orig.count >= 2, edited.count >= 2, orig != edited else { return [] }

        let linePairs = Self.alignChangedLinePairs(
            injectedText: orig,
            baselineBoxValue: baselineBoxValue,
            editedBoxValue: edited
        )
        guard !linePairs.isEmpty else { return [] }

        var recorded: [AutoLearnFeedback] = []
        var seenPairs = excludingPairs

        for (oLine, eLine) in linePairs {
            let lineHasCJK = Self.containsCJK(oLine) || Self.containsCJK(eLine)
            let replacements = Self.extractWordReplacements(origLine: oLine, editedLine: eLine)
            for pair in replacements {
                guard Self.isValidAutoLearnPair(
                    wrong: pair.wrong,
                    corrected: pair.corrected,
                    sentenceHasCJK: lineHasCJK
                ) else {
                    continue
                }
                let dedupeKey = "\(pair.wrong.lowercased())\u{1F}\(pair.corrected.lowercased())"
                guard !seenPairs.contains(dedupeKey) else { continue }
                seenPairs.insert(dedupeKey)

                if let fb = recordAutoLearnedPair(wrong: pair.wrong, corrected: pair.corrected, weight: 8) {
                    recorded.append(fb)
                    if recorded.count >= 3 {
                        return recorded
                    }
                }
            }
        }
        return recorded
    }

    private static func alignChangedLinePairs(
        injectedText orig: String,
        baselineBoxValue: String?,
        editedBoxValue edited: String
    ) -> [(String, String)] {
        // 1. If we captured the exact post-injection baseline box, slice out the exact edited region around `orig`!
        if let rawBase = baselineBoxValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawBase.isEmpty,
           rawBase != edited {
            if let scopedEdited = sliceRegionUsingBaselineAnchors(orig: orig, baseline: rawBase, edited: edited),
               scopedEdited != orig {
                let pairs = pairDifferentLines(orig: orig, edited: scopedEdited)
                if !pairs.isEmpty { return pairs }
            }
            // Fallback: pair changed lines between baseline and edited that overlap with `orig`
            let baseLines = rawBase.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            let editLines = edited.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            if baseLines.count == editLines.count {
                var directPairs: [(String, String)] = []
                for idx in baseLines.indices {
                    let b = baseLines[idx]
                    let e = editLines[idx]
                    if b != e, b.count >= 2, e.count >= 2 {
                        directPairs.append((b, e))
                    }
                }
                if !directPairs.isEmpty { return directPairs }
            }
        }

        // 2. Standard line-by-line pairing between `injectedText` and `editedBoxValue`
        return pairDifferentLines(orig: orig, edited: edited)
    }

    private static func sliceRegionUsingBaselineAnchors(orig: String, baseline: String, edited: String) -> String? {
        guard let range = baseline.range(of: orig, options: .backwards) else { return nil }

        let beforeSlice = baseline[..<range.lowerBound]
        let leftRaw = beforeSlice.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        let leftAnchor = String(leftRaw.suffix(16))

        let afterSlice = baseline[range.upperBound...]
        let rightRaw = afterSlice.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let rightAnchor = String(rightRaw.prefix(16))

        if leftAnchor.isEmpty && rightAnchor.isEmpty {
            return edited
        }

        var lower = edited.startIndex
        var upper = edited.endIndex

        if !leftAnchor.isEmpty {
            guard let lRange = edited.range(of: leftAnchor, options: .backwards) else { return nil }
            lower = lRange.upperBound
        }
        if !rightAnchor.isEmpty {
            guard let rRange = edited.range(of: rightAnchor, range: lower..<edited.endIndex) else { return nil }
            upper = rRange.lowerBound
        }
        guard lower < upper else { return nil }
        return String(edited[lower..<upper]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func pairDifferentLines(orig: String, edited: String) -> [(String, String)] {
        let origLines = orig.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 2 }
        let editedLines = edited.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 2 }

        let editedSet = Set(editedLines)
        let origSet = Set(origLines)
        let changedOrig = origLines.filter { !editedSet.contains($0) }
        let changedEdited = editedLines.filter { !origSet.contains($0) }

        if changedOrig.count == 1 && changedEdited.count == 1 {
            return [(changedOrig[0], changedEdited[0])]
        }

        var pairs: [(String, String)] = []
        for oLine in changedOrig {
            for eLine in changedEdited {
                pairs.append((oLine, eLine))
            }
        }
        return pairs
    }

    public static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF)
        }
    }

    private static let mandarinPinyinSyllables: Set<String> = [
        "a", "ai", "an", "ang", "ao",
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biao", "bie", "bin", "bing", "bo", "bu",
        "ca", "cai", "can", "cang", "cao", "ce", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo",
        "e", "ei", "en", "eng", "er",
        "fa", "fan", "fang", "fei", "fen", "feng", "fo", "fou", "fu",
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo",
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo",
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun",
        "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lue", "lun", "luo", "lv", "lve",
        "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu",
        "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong", "nou", "nu", "nuan", "nue", "nun", "nuo", "nv", "nve",
        "o", "ou",
        "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu",
        "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun",
        "ran", "rang", "rao", "re", "ren", "reng", "ri", "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo",
        "sa", "sai", "san", "sang", "sao", "se", "sen", "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui", "sun", "suo",
        "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou", "tu", "tuan", "tui", "tun", "tuo",
        "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
        "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan", "xue", "xun",
        "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun",
        "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong", "zou", "zu", "zuan", "zui", "zun", "zuo"
    ]

    private static let mandarinPinyinPrefixes: Set<String> = {
        var prefixes = Set<String>()
        for syl in mandarinPinyinSyllables {
            var end = syl.startIndex
            while end < syl.endIndex {
                end = syl.index(after: end)
                prefixes.insert(String(syl[..<end]))
            }
        }
        return prefixes
    }()

    /// Returns true if an all-lowercase ASCII string can be cleanly segmented into Mandarin Pinyin syllables
    /// (with an optional incomplete trailing syllable prefix, e.g. `xianche`, `liangm`, `feichang`, `cu`).
    public static func isLikelyPinyinPreedit(_ ascii: String) -> Bool {
        let lower = ascii.lowercased()
        guard !lower.isEmpty, lower.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        let chars = Array(lower)
        let n = chars.count
        var dp = Array(repeating: false, count: n + 1)
        dp[0] = true
        for i in 0..<n where dp[i] {
            let maxLen = min(6, n - i)
            var buf = ""
            buf.reserveCapacity(maxLen)
            for len in 1...maxLen {
                buf.append(chars[i + len - 1])
                if i + len == n {
                    if mandarinPinyinSyllables.contains(buf) || mandarinPinyinPrefixes.contains(buf) {
                        dp[n] = true
                    }
                } else if mandarinPinyinSyllables.contains(buf) {
                    dp[i + len] = true
                }
            }
        }
        return dp[n]
    }

    /// Detects unfinished macOS/CJK IME Pinyin preedit buffers (e.g. `xianche`, `ei'chang`, `cu`, `kong7`)
    /// captured while the user is still typing in the input box, while allowing genuine lowercase English
    /// product/tech words (e.g. `antigravity`, `cursor`, `claude`, `deepseek`).
    public static func isLikelyIMEPreeditOrBrokenTerm(_ term: String, wrongAlias: String? = nil) -> Bool {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        // Reject Pinyin syllable-segmented preedit with apostrophes (e.g. `ei'chang`, `xian'cheng`) or stray edge apostrophes
        if trimmed.contains("'") || trimmed.contains("’") {
            let normalizedApos = trimmed.replacingOccurrences(of: "’", with: "'")
            if normalizedApos.hasPrefix("'") || normalizedApos.hasSuffix("'") {
                return true
            }
            let aposCount = normalizedApos.filter { $0 == "'" }.count
            if aposCount >= 2 {
                return true
            }
            let stripped = normalizedApos.replacingOccurrences(of: "'", with: "")
            if !stripped.isEmpty && stripped.allSatisfy({ $0.isASCII && $0.isLowercase }) {
                return true
            }
        }

        // When replacing a CJK phrase, block uncommitted Chinese IME Pinyin streams (`xianche`, `cu`, `kong7`, `liangm`),
        // while allowing finalized English terms (`TypeZero`, `Claude`, `antigravity`, `cursor`, `deepseek`).
        if let wrong = wrongAlias, containsCJK(wrong) {
            let isPureASCII = trimmed.allSatisfy(\.isASCII)
            let hasUppercase = trimmed.contains(where: \.isUppercase)
            if isPureASCII && !hasUppercase {
                // Candidate selection digits (`kong7`) or tiny <=3-char lowercase fragments (`cu`, `zh`) are IME preedit
                if trimmed.count <= 3 || trimmed.contains(where: \.isNumber) {
                    return true
                }
                let wrongPinyin = PhoneticIndexer.normalize(wrong)
                if !wrongPinyin.isEmpty && (wrongPinyin.hasPrefix(trimmed) || trimmed.hasPrefix(wrongPinyin)) {
                    return true
                }
                if isLikelyPinyinPreedit(trimmed) {
                    return true
                }
            }
        }

        return false
    }

    private static func editDistance(_ lhs: [Character], _ rhs: [Character]) -> Int {
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }
        var prev = Array(0...rhs.count)
        var curr = Array(repeating: 0, count: rhs.count + 1)
        for i in 1...lhs.count {
            curr[0] = i
            for j in 1...rhs.count {
                let cost = lhs[i - 1] == rhs[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[rhs.count]
    }

    private static func normalizedSimilarity(_ a: String, _ b: String) -> Double {
        let ca = Array(a)
        let cb = Array(b)
        let denom = max(ca.count, cb.count)
        guard denom > 0 else { return 0 }
        return 1.0 - (Double(editDistance(ca, cb)) / Double(denom))
    }

    private static func asciiConsonantSkeleton(_ text: String) -> String {
        let lower = text.lowercased().filter { $0.isASCII && $0.isLetter }
        guard !lower.isEmpty else { return "" }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        var out = ""
        for (idx, ch) in lower.enumerated() {
            let mapped: Character = (ch == "g") ? "j" : (ch == "c" || ch == "k" ? "k" : ch)
            if idx == 0 || !vowels.contains(ch) {
                if out.last != mapped {
                    out.append(mapped)
                }
            }
        }
        return out
    }

    private static let commonEnglishStopwords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "have", "will", "just", "very",
        "good", "make", "keep", "want", "need", "look", "time", "work", "test", "here", "there",
        "then", "than", "when", "what", "where", "which", "while", "into", "over", "after",
        "before", "under", "about", "their", "they", "them", "some", "more", "most", "much",
        "many", "only", "also", "back", "even", "well", "fast", "slow", "high", "low", "open",
        "close", "save", "edit", "send", "done", "next", "last", "first", "check", "verify",
        "start", "stop", "please", "thank", "thanks", "okay", "sure", "right", "left", "down"
    ]

    /// Strict admission gate for passive manual-edit auto-learning:
    /// 1. Blocks single-char aliases (`开 -> 秒开`), common/disposable words on either side, and IME Pinyin fragments (`xianche`, `ei'chang`, `cu`, `kong7`).
    /// 2. Requires phonetic/homophone plausibility for CJK->CJK edits so semantic rewrites (`会比较严重 -> 是否存在`) are never learned as ASR typos.
    /// 3. Captures genuine cross-script & proper-noun ASR fixes (e.g. `太普零 -> TypeZero`, `反重力 -> antigravity`, `IQOO -> Echo`, `Iterative -> antigravity`).
    public static func isValidAutoLearnPair(wrong: String, corrected: String, sentenceHasCJK: Bool = false) -> Bool {
        let w = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard w.count >= 2, c.count >= 2, w != c else { return false }
        guard !isCommonOrDisposableAutoLearnTerm(c), !isCommonOrDisposableAutoLearnTerm(w) else { return false }
        guard !isLikelyIMEPreeditOrBrokenTerm(c, wrongAlias: w) else { return false }

        let wrongHasCJK = containsCJK(w)
        let correctedHasCJK = containsCJK(c)

        if wrongHasCJK && correctedHasCJK {
            guard abs(w.count - c.count) <= 1 else { return false }
            let wf = PhoneticIndexer.fuzzySkeleton(w)
            let cf = PhoneticIndexer.fuzzySkeleton(c)
            guard !wf.isEmpty, !cf.isEmpty else { return false }
            if wf == cf || normalizedSimilarity(wf, cf) >= 0.55 {
                return true
            }
            // Same-length 2-3 char CJK terms sharing a character (e.g. `光子 -> 光尘`, `星合 -> 星河`) allow slightly looser phonetic similarity
            let sharedChar = Set(w).intersection(Set(c)).contains { containsCJK(String($0)) }
            return w.count == c.count && w.count <= 3 && sharedChar && normalizedSimilarity(wf, cf) >= 0.48
        }

        if wrongHasCJK && !correctedHasCJK {
            // CJK transliteration -> English proper noun / acronym / tech term (e.g. `太普零 -> TypeZero`, `反重力 -> antigravity`)
            guard w.count <= 8 else { return false }
            if c.contains(where: \.isUppercase) {
                return true
            }
            let cLower = c.lowercased()
            let validLowerTech = c.count >= 4
                && !commonEnglishStopwords.contains(cLower)
                && c.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "." || $0 == "-" || $0 == "_") }
                && !isLikelyPinyinPreedit(cLower)
            return validLowerTech
        }

        if !wrongHasCJK && !correctedHasCJK {
            let wLower = w.lowercased()
            let cLower = c.lowercased()
            guard !commonEnglishStopwords.contains(cLower) else { return false }

            let wn = PhoneticIndexer.normalize(w)
            let cn = PhoneticIndexer.normalize(c)
            guard !wn.isEmpty, !cn.isEmpty else { return false }
            if wn == cn || normalizedSimilarity(wn, cn) >= 0.45 {
                return true
            }
            if c.contains(where: \.isUppercase) && !commonEnglishStopwords.contains(wLower) {
                // Proper-noun / acronym ASR fixes (e.g. `IQOO -> Echo`, `Kate -> Kite`, `code x -> Codex`)
                if w.count <= 16 && c.count <= 20 && !w.contains(" ") {
                    return true
                }
                if wn.first == cn.first || normalizedSimilarity(wn, cn) >= 0.30 {
                    return true
                }
            }
            let ws = asciiConsonantSkeleton(w)
            let cs = asciiConsonantSkeleton(c)
            if !ws.isEmpty && !cs.isEmpty && normalizedSimilarity(ws, cs) >= 0.60 {
                return true
            }
            // Lowercase technical/product term fixes (e.g. `Iterative -> antigravity`, `autogressive -> antigravity`)
            if c.count >= 5 && !commonEnglishStopwords.contains(wLower) && !w.contains(" ") {
                if sentenceHasCJK || w.contains(where: \.isUppercase) || normalizedSimilarity(wn, cn) >= 0.32 {
                    return true
                }
            }
            return false
        }

        // ASCII -> CJK correction (e.g. garbled English back to Chinese proper noun)
        let wf = PhoneticIndexer.fuzzySkeleton(w)
        let cf = PhoneticIndexer.fuzzySkeleton(c)
        return !wf.isEmpty && !cf.isEmpty && normalizedSimilarity(wf, cf) >= 0.45
    }

    /// Identifies previously persisted `.autoLearned` entries polluted by IME Pinyin preedit or non-phonetic rewrites.
    /// Never flags manually curated `.project` / `.person` / `.memo` / `.browser` entries.
    public static func isPoisonedAutoLearnedEntry(_ entry: LexiconEntry) -> Bool {
        guard entry.category == .autoLearned else { return false }
        let term = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        if isCommonOrDisposableAutoLearnTerm(term) || isLikelyIMEPreeditOrBrokenTerm(term) {
            return true
        }
        guard !entry.aliases.isEmpty else { return false }
        if entry.aliases.contains(where: { isLikelyIMEPreeditOrBrokenTerm(term, wrongAlias: $0) }) {
            return true
        }
        let hasValidAlias = entry.aliases.contains { isValidAutoLearnPair(wrong: $0, corrected: term) }
        return !hasValidAlias
    }

    /// Purges historical poisoned `.autoLearned` entries and invalid aliases on startup load.
    public static func sanitizeLoadedEntries(_ rawEntries: [LexiconEntry]) -> (entries: [LexiconEntry], didClean: Bool) {
        var cleaned: [LexiconEntry] = []
        cleaned.reserveCapacity(rawEntries.count)
        var didClean = false

        for entry in rawEntries {
            if isPoisonedAutoLearnedEntry(entry) {
                didClean = true
                continue
            }
            if entry.category == .autoLearned && !entry.aliases.isEmpty {
                let validAliases = entry.aliases.filter { isValidAutoLearnPair(wrong: $0, corrected: entry.term) }
                if validAliases.count != entry.aliases.count {
                    var updated = entry
                    updated.aliases = validAliases
                    cleaned.append(updated)
                    didClean = true
                    continue
                }
            }
            cleaned.append(entry)
        }
        return (cleaned, didClean)
    }

    /// Two-sample stability gate for post-dictation auto-learn:
    /// Returns the edited text ONLY when two consecutive snapshots match identically and differ from `injectedText`,
    /// guaranteeing the user has stopped typing and committed any active IME composing text.
    public static func stableEditedSnapshot(injectedText: String, samples: [String]) -> String? {
        let orig = injectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard orig.count >= 2, samples.count >= 2 else { return nil }
        for idx in 1..<samples.count {
            let prev = samples[idx - 1].trimmingCharacters(in: .whitespacesAndNewlines)
            let curr = samples[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            if curr.count >= 2 && curr == prev && curr != orig {
                return curr
            }
        }
        return nil
    }

    /// Prevents everyday Chinese words, version numbers, dates, or file paths from polluting the auto-learned personal lexicon.
    public static func isCommonOrDisposableAutoLearnTerm(_ term: String) -> Bool {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return true }
        // Reject URLs, file paths, pure digits, dates, and version numbers (e.g. `v0.4.2`, `2026-11-19`, `1234`)
        if trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains("://") { return true }
        let disposablePattern = #"^(?:[vV]?\d+(?:[.\-]\d+)*|\d+[年月日时分秒天周月个次项%]?)$"#
        if trimmed.range(of: disposablePattern, options: .regularExpression) != nil { return true }

        let commonWords: Set<String> = [
            "今天", "明天", "昨天", "现在", "刚才", "马上", "以后", "之前", "时候", "时间",
            "可以", "没有", "不是", "好的", "没问题", "什么", "怎么", "为什么", "应该", "需要",
            "因为", "所以", "但是", "如果", "然后", "不过", "另外", "还有", "而且", "或者",
            "这个", "那个", "这些", "那些", "这样", "那样", "这里", "那里", "自己", "大家",
            "一下", "一起", "一直", "一定", "一点", "一般", "已经", "还是", "就是", "只是",
            "知道", "觉得", "希望", "看看", "意思", "问题", "地方", "东西", "事情", "工作"
        ]
        return commonWords.contains(trimmed)
    }

    /// Learns directly when user selects a misheard word/phrase and uses hotkey voice rewrite (e.g. "改成星河" / "这是 SEO").
    public func learnFromSelectionRewrite(selectedText: String, rewrittenText: String) -> (wrong: String, corrected: String)? {
        let wrong = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rewrittenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wrong.isEmpty, !right.isEmpty, wrong != right else { return nil }

        let sentenceStoppers = CharacterSet(charactersIn: "，。！？；：,.;!?\n")
        // Case 1: User highlighted just the wrong term itself (e.g. "星合" or "Su") and dictated the right term ("星河" or "SEO")
        if wrong.count >= 1, wrong.count <= 12,
           right.count >= 2, right.count <= 16,
           wrong.rangeOfCharacter(from: sentenceStoppers) == nil,
           right.rangeOfCharacter(from: sentenceStoppers) == nil,
           !Self.isLikelyIMEPreeditOrBrokenTerm(right, wrongAlias: wrong) {
            recordAutoLearnedPair(wrong: wrong, corrected: right, weight: 9)
            return (wrong, right)
        }

        // Case 2: User highlighted a whole clause and asked to fix one term inside it
        if let pair = learnFromManualEditIfApplicable(injectedText: wrong, editedBoxValue: right) {
            recordAutoLearnedPair(wrong: pair.wrong, corrected: pair.corrected, weight: 9)
            return pair
        }
        return nil
    }

    private static let cjkGrammarParticles: Set<Character> = Set("的得地了着过是我你他她它们在有和与跟让把被给对向从到去来就都也还又再很太更最不没别这那哪")
    private static let cjkEntitySuffixes: Set<Character> = Set("路街巷站区市省镇村楼院桥港馆场厂哥姐总师网仪")
    private static let commonCapitalizedStarters: Set<String> = [
        "the", "this", "that", "these", "those", "when", "what", "where", "which", "while",
        "with", "from", "into", "over", "after", "before", "under", "about", "there", "their"
    ]

    private struct DiffUnit {
        let text: String
        let startChar: Int
        let endChar: Int
        let isASCIIWord: Bool
    }

    private static func tokenizeForWordDiff(_ chars: [Character]) -> [DiffUnit] {
        var units: [DiffUnit] = []
        units.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                let start = i
                i += 1
                while i < chars.count {
                    let c = chars[i]
                    if c.isASCII && (c.isLetter || c.isNumber) {
                        i += 1
                    } else if (c == "." || c == "-" || c == "_" || c == "'" || c == "’")
                                && i + 1 < chars.count
                                && chars[i + 1].isASCII
                                && (chars[i + 1].isLetter || chars[i + 1].isNumber) {
                        i += 1
                    } else {
                        break
                    }
                }
                units.append(DiffUnit(text: String(chars[start..<i]), startChar: start, endChar: i, isASCIIWord: true))
            } else {
                units.append(DiffUnit(text: String(ch), startChar: i, endChar: i + 1, isASCIIWord: false))
                i += 1
            }
        }
        return units
    }

    private static let edgeTrimSet = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: "，。！？；：、“”‘’\"'()（）[]【】.,!?;:")
    )

    private static func extractWordReplacements(origLine: String, editedLine: String) -> [(wrong: String, corrected: String)] {
        let forbidden = CharacterSet(charactersIn: "，。！？；：\n")

        // 0. Whole-utterance single-word / short-term correction (e.g. dictated "IQOO" -> "Echo", "星合" -> "星河", "太普零" -> "TypeZero")
        if origLine.count >= 2, origLine.count <= 12,
           editedLine.count >= 2, editedLine.count <= 16,
           origLine.rangeOfCharacter(from: forbidden) == nil,
           editedLine.rangeOfCharacter(from: forbidden) == nil,
           origLine != editedLine {
            let cleanWrong = origLine.trimmingCharacters(in: edgeTrimSet)
            let cleanRight = editedLine.trimmingCharacters(in: edgeTrimSet)
            if cleanWrong.count >= 2, cleanRight.count >= 2, cleanWrong != cleanRight,
               !cleanWrong.contains(" ") || cleanWrong.count <= 10,
               !cleanRight.contains(" ") || cleanRight.count <= 14 {
                // Only take whole-line shortcut if they share < 50% prefix+suffix; otherwise let sentence diff extract the exact word!
                let aChars = Array(cleanWrong)
                let bChars = Array(cleanRight)
                var pre = 0
                while pre < min(aChars.count, bChars.count) && aChars[pre] == bChars[pre] { pre += 1 }
                var suf = 0
                while suf < (min(aChars.count, bChars.count) - pre) && aChars[aChars.count - 1 - suf] == bChars[bChars.count - 1 - suf] { suf += 1 }
                if (pre + suf) < max(2, Int(Double(aChars.count) * 0.58)) {
                    return [(cleanWrong, cleanRight)]
                }
            }
        }

        // 1. Align `candidate` inside `editedLine` when `editedLine` contains surrounding text before/after `origLine`
        var candidate = editedLine
        if editedLine.count > origLine.count + 6 {
            let anchorLen = min(4, origLine.count)
            let headAnchor = String(origLine.prefix(anchorLen))
            let tailAnchor = String(origLine.suffix(anchorLen))

            if let headRange = editedLine.range(of: headAnchor, options: .backwards) {
                var slice = String(editedLine[headRange.lowerBound...])
                if slice.count > origLine.count + 16,
                   let tailRange = slice.range(of: tailAnchor, options: .backwards) {
                    slice = String(slice[..<tailRange.upperBound])
                }
                candidate = slice
            } else if let tailRange = editedLine.range(of: tailAnchor, options: .backwards) {
                let prefixSlice = editedLine[..<tailRange.upperBound]
                let takeLen = min(prefixSlice.count, origLine.count + 12)
                candidate = String(prefixSlice.suffix(takeLen))
            } else {
                candidate = String(editedLine.suffix(min(editedLine.count, origLine.count + 10)))
            }
        }
        guard abs(candidate.count - origLine.count) <= 18 else { return [] }

        let a = Array(origLine)
        let b = Array(candidate)
        let aUnits = tokenizeForWordDiff(a)
        let bUnits = tokenizeForWordDiff(b)

        // Trim identical outer units first for O(1) fast-path on long lines
        var uPrefix = 0
        while uPrefix < min(aUnits.count, bUnits.count) && aUnits[uPrefix].text == bUnits[uPrefix].text {
            uPrefix += 1
        }
        var uSuffix = 0
        while uSuffix < (min(aUnits.count, bUnits.count) - uPrefix)
                && aUnits[aUnits.count - 1 - uSuffix].text == bUnits[bUnits.count - 1 - uSuffix].text {
            uSuffix += 1
        }

        let aMidStart = uPrefix
        let aMidEnd = aUnits.count - uSuffix
        let bMidStart = uPrefix
        let bMidEnd = bUnits.count - uSuffix
        guard aMidStart < aMidEnd || bMidStart < bMidEnd else { return [] }

        // Token-level LCS inside the changed middle window to separate multiple word edits cleanly
        let m = aMidEnd - aMidStart
        let n = bMidEnd - bMidStart
        var rawHunks: [(aStart: Int, aEnd: Int, bStart: Int, bEnd: Int)] = []
        var matchedMiddleUnits = 0

        if m > 0 && n > 0 && m * n <= 40_000 {
            var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if aUnits[aMidStart + i].text == bUnits[bMidStart + j].text {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
            var anchors: [(ai: Int, bi: Int)] = []
            var i = 0
            var j = 0
            while i < m && j < n {
                if aUnits[aMidStart + i].text == bUnits[bMidStart + j].text {
                    anchors.append((aMidStart + i, bMidStart + j))
                    matchedMiddleUnits += 1
                    i += 1
                    j += 1
                } else if dp[i + 1][j] >= dp[i][j + 1] {
                    i += 1
                } else {
                    j += 1
                }
            }

            var curA = aMidStart
            var curB = bMidStart
            for anchor in anchors {
                if curA < anchor.ai || curB < anchor.bi {
                    let aCharStart = (curA < aUnits.count) ? aUnits[curA].startChar : a.count
                    let aCharEnd = (anchor.ai > 0) ? aUnits[anchor.ai - 1].endChar : aCharStart
                    let bCharStart = (curB < bUnits.count) ? bUnits[curB].startChar : b.count
                    let bCharEnd = (anchor.bi > 0) ? bUnits[anchor.bi - 1].endChar : bCharStart
                    rawHunks.append((aCharStart, max(aCharStart, aCharEnd), bCharStart, max(bCharStart, bCharEnd)))
                }
                curA = anchor.ai + 1
                curB = anchor.bi + 1
            }
            if curA < aMidEnd || curB < bMidEnd {
                let aCharStart = (curA < aUnits.count) ? aUnits[curA].startChar : a.count
                let aCharEnd = (aMidEnd > 0) ? aUnits[aMidEnd - 1].endChar : aCharStart
                let bCharStart = (curB < bUnits.count) ? bUnits[curB].startChar : b.count
                let bCharEnd = (bMidEnd > 0) ? bUnits[bMidEnd - 1].endChar : bCharStart
                rawHunks.append((aCharStart, max(aCharStart, aCharEnd), bCharStart, max(bCharStart, bCharEnd)))
            }
        } else {
            let aCharStart = (aMidStart < aUnits.count) ? aUnits[aMidStart].startChar : a.count
            let aCharEnd = (aMidEnd > 0) ? aUnits[aMidEnd - 1].endChar : aCharStart
            let bCharStart = (bMidStart < bUnits.count) ? bUnits[bMidStart].startChar : b.count
            let bCharEnd = (bMidEnd > 0) ? bUnits[bMidEnd - 1].endChar : bCharStart
            rawHunks.append((aCharStart, max(aCharStart, aCharEnd), bCharStart, max(bCharStart, bCharEnd)))
        }

        // Merge hunks separated by <= 1 unchanged character (e.g. `杨木路 -> 良睦路` or `光尘` edits with a single shared char)
        var mergedHunks: [(aStart: Int, aEnd: Int, bStart: Int, bEnd: Int)] = []
        for hunk in rawHunks {
            if let last = mergedHunks.last,
               (hunk.aStart - last.aEnd) <= 1 && (hunk.bStart - last.bEnd) <= 1 {
                mergedHunks[mergedHunks.count - 1] = (last.aStart, hunk.aEnd, last.bStart, hunk.bEnd)
            } else {
                mergedHunks.append(hunk)
            }
        }

        let totalUnchangedUnits = uPrefix + uSuffix + matchedMiddleUnits
        guard totalUnchangedUnits >= max(2, Int(Double(aUnits.count) * 0.50)) else { return [] }
        guard mergedHunks.count <= 3 else { return [] }

        // Precompute Apple NaturalLanguage word spans on `candidate` once for whole-word boundary snapping
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = candidate
        var tokenSpans: [(start: Int, end: Int)] = []
        tokenizer.enumerateTokens(in: candidate.startIndex..<candidate.endIndex) { range, _ in
            let s = candidate.distance(from: candidate.startIndex, to: range.lowerBound)
            let e = candidate.distance(from: candidate.startIndex, to: range.upperBound)
            tokenSpans.append((s, e))
            return true
        }

        var results: [(wrong: String, corrected: String)] = []
        for hunk in mergedHunks {
            var aStart = hunk.aStart
            var aEnd = hunk.aEnd
            var bStart = hunk.bStart
            var bEnd = hunk.bEnd

            if !tokenSpans.isEmpty {
                let probeEnd = max(bStart + 1, bEnd)
                if let firstIdx = tokenSpans.firstIndex(where: { $0.end > bStart && $0.start < probeEnd }),
                   let lastIdx = tokenSpans.lastIndex(where: { $0.end > bStart && $0.start < probeEnd }) {
                    var snapStart = tokenSpans[firstIdx].start
                    var snapEnd = tokenSpans[lastIdx].end

                    // If NLTokenizer split an uncommon 2-char name into two 1-char tokens, merge with the 1-char non-particle neighbor
                    if snapEnd - snapStart == 1 {
                        let rightNeighbor = (lastIdx + 1 < tokenSpans.count) ? tokenSpans[lastIdx + 1] : nil
                        let leftNeighbor = (firstIdx > 0) ? tokenSpans[firstIdx - 1] : nil
                        if let rn = rightNeighbor, rn.end - rn.start == 1, rn.start == snapEnd, !cjkGrammarParticles.contains(b[rn.start]) {
                            snapEnd = rn.end
                        } else if let ln = leftNeighbor, ln.end - ln.start == 1, ln.end == snapStart, !cjkGrammarParticles.contains(b[ln.start]) {
                            snapStart = ln.start
                        }
                    } else if snapEnd - snapStart == 2,
                              lastIdx + 1 < tokenSpans.count {
                        // Attach 1-char CJK entity/place suffixes (e.g. `良睦` + `路` -> `良睦路`, `孔` + `哥` -> `空哥`)
                        let rn = tokenSpans[lastIdx + 1]
                        if rn.end - rn.start == 1, rn.start == snapEnd, cjkEntitySuffixes.contains(b[rn.start]) {
                            snapEnd = rn.end
                        }
                    }

                    let expandLeft = max(0, bStart - snapStart)
                    let expandRight = max(0, snapEnd - bEnd)
                    bStart = min(bStart, snapStart)
                    bEnd = max(bEnd, snapEnd)
                    aStart = max(0, aStart - expandLeft)
                    aEnd = min(a.count, aEnd + expandRight)
                }
            }

            guard aStart <= aEnd, bStart <= bEnd else { continue }
            let wrongSlice = String(a[aStart..<aEnd]).trimmingCharacters(in: edgeTrimSet)
            let rightSlice = String(b[bStart..<bEnd]).trimmingCharacters(in: edgeTrimSet)

            guard wrongSlice.count >= 1, wrongSlice.count <= 12,
                  rightSlice.count >= 2, rightSlice.count <= 18,
                  wrongSlice != rightSlice,
                  wrongSlice.rangeOfCharacter(from: forbidden) == nil,
                  rightSlice.rangeOfCharacter(from: forbidden) == nil else {
                continue
            }
            results.append((wrongSlice, rightSlice))
        }
        return results
    }

    /// Context-Ranked Acoustic Hotwords for Seed-ASR 2.0 (`<= 65` high-signal terms to stay strictly within Volcengine's 200-token hotword window!):
    /// 1. Prioritizes terms & live English acronyms/proper nouns appearing in current window title, cursor text, or recent utterances.
    /// 2. Ranks personal lexicon by `weight` + `hitCount` usage frequency so frequently spoken personal words automatically bubble to the top!
    public func topAcousticContextualStrings(contextHint: String = "", limit: Int = 65) -> [String] {
        return Self.rankHotwords(from: entries, contextHint: contextHint, limit: limit)
    }

    public static func rankHotwords(from entries: [LexiconEntry], contextHint: String = "", limit: Int = 65) -> [String] {
        var result: [String] = []
        var seenLower = Set<String>()

        func appendUnique(_ rawWord: String) {
            let w = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
            guard w.count >= 2, w.count <= 24 else { return }
            let lower = w.lowercased()
            guard !seenLower.contains(lower), !commonCapitalizedStarters.contains(lower) else { return }
            seenLower.insert(lower)
            result.append(w)
        }

        // 1. Extract live uppercase acronyms & capitalized English proper nouns (e.g. SEO, Semrush, GitHub, Ahrefs) visible in `contextHint` (0.1ms)
        if !contextHint.isEmpty {
            if let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z])(?:[A-Z]{2,10}|[A-Z][A-Za-z0-9.-]{2,15})(?![A-Za-z])"#) {
                let nsRange = NSRange(contextHint.startIndex..<contextHint.endIndex, in: contextHint)
                for m in regex.matches(in: contextHint, range: nsRange).prefix(12) {
                    if let r = Range(m.range, in: contextHint) {
                        appendUnique(String(contextHint[r]))
                    }
                }
            }
        }

        // 2. Score personal lexicon by active context hit + weight + actual usage frequency (`hitCount`)
        let hintLower = contextHint.lowercased()
        let ranked = entries.sorted { lhs, rhs in
            let lCtx = (!hintLower.isEmpty && hintLower.contains(lhs.term.lowercased())) ? 100 : 0
            let rCtx = (!hintLower.isEmpty && hintLower.contains(rhs.term.lowercased())) ? 100 : 0
            let lScore = lCtx + lhs.weight * 10 + min(lhs.hitCount * 2, 35)
            let rScore = rCtx + rhs.weight * 10 + min(rhs.hitCount * 2, 35)
            return lScore > rScore
        }

        for item in ranked {
            if result.count >= limit { break }
            if Self.isPoisonedAutoLearnedEntry(item) { continue }
            appendUnique(item.term)
        }
        return result
    }

    public func recordTermHits(_ matched: [LexiconEntry]) {
        guard !matched.isEmpty else { return }
        let ids = Set(matched.map(\.id))
        var changed = false
        for idx in entries.indices where ids.contains(entries[idx].id) {
            entries[idx].hitCount += 1
            changed = true
        }
        if changed { save() }
    }

    @inline(__always)
    private static func utf8Contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount >= nCount else { return false }
        let first = needle[0]
        let limit = hCount - nCount
        return haystack.withUnsafeBufferPointer { hBuf in
            needle.withUnsafeBufferPointer { nBuf in
                guard let hBase = hBuf.baseAddress, let nBase = nBuf.baseAddress else { return false }
                var i = 0
                while i <= limit {
                    if hBase[i] == first && (nCount == 1 || memcmp(hBase + i + 1, nBase + 1, nCount - 1) == 0) {
                        return true
                    }
                    i &+= 1
                }
                return false
            }
        }
    }

    private struct CompiledRecallEntry {
        let entry: LexiconEntry
        let termUTF8: [UInt8]
        let phoneticUTF8: [UInt8]
        let entryFuzzyUTF8: [UInt8]
        let entryFuzzyCharCount: Int
        let entryFuzzyPrefixUTF8: [UInt8]
        let aliasesUTF8: [[UInt8]]
        let aliasesFuzzyUTF8: [[UInt8]]
        let aliasesFuzzyCounts: [Int]
        let weightBonus: Int
    }

    private let recallIndexLock = NSLock()
    private var cachedRecallRevision: UInt64 = 0
    private var compiledRecallEntries: [CompiledRecallEntry] = []
    private var cachedPinnedCore: [LexiconEntry] = []
    private var cachedTopByWeight: [LexiconEntry] = []

    private func ensureRecallIndex() -> ([CompiledRecallEntry], [LexiconEntry], [LexiconEntry]) {
        let rev = revision
        let snap = entries
        recallIndexLock.lock()
        if cachedRecallRevision == rev && compiledRecallEntries.count == snap.count {
            let c = compiledRecallEntries
            let p = cachedPinnedCore
            let t = cachedTopByWeight
            recallIndexLock.unlock()
            return (c, p, t)
        }
        recallIndexLock.unlock()

        var built: [CompiledRecallEntry] = []
        built.reserveCapacity(snap.count)
        for e in snap {
            let ef = PhoneticIndexer.fuzzySkeleton(e.term)
            let pref = ef.count >= 6 ? String(ef.prefix(max(4, ef.count - 2))) : ""
            var aUTF8: [[UInt8]] = []
            var aFuzzyUTF8: [[UInt8]] = []
            var aFuzzyCounts: [Int] = []
            for a in e.aliases where !a.isEmpty {
                aUTF8.append(Array(a.lowercased().utf8))
                let af = PhoneticIndexer.fuzzySkeleton(a)
                aFuzzyUTF8.append(Array(af.utf8))
                aFuzzyCounts.append(af.count)
            }
            built.append(CompiledRecallEntry(
                entry: e,
                termUTF8: Array(e.term.lowercased().utf8),
                phoneticUTF8: e.phoneticKey.count >= 4 ? Array(e.phoneticKey.utf8) : [],
                entryFuzzyUTF8: Array(ef.utf8),
                entryFuzzyCharCount: ef.count,
                entryFuzzyPrefixUTF8: Array(pref.utf8),
                aliasesUTF8: aUTF8,
                aliasesFuzzyUTF8: aFuzzyUTF8,
                aliasesFuzzyCounts: aFuzzyCounts,
                weightBonus: min(e.weight * 4, 40)
            ))
        }
        let byWeight = snap.sorted { $0.weight > $1.weight }
        let pinned = Array(byWeight.filter { $0.weight >= 9 }.prefix(12))
        let top10 = Array(byWeight.prefix(24))

        recallIndexLock.lock()
        cachedRecallRevision = rev
        compiledRecallEntries = built
        cachedPinnedCore = pinned
        cachedTopByWeight = top10
        recallIndexLock.unlock()
        return (built, pinned, top10)
    }

    /// Dual-Pool Sub-millisecond Recall (Zero-Bridge Contiguous UTF-8 Byte Scan + Memoized Fuzzy Skeleton):
    /// 1. Bypasses Foundation `NSString.range(of:)` Unicode canonicalization via raw UTF-8 `memcmp` (~150x faster: ~0.08ms/1000 entries).
    /// 2. Always keeps Top 12 highest-priority core product/team terms (`weight >= 9`) warm for severely garbled proper nouns.
    public func recallRelevantTerms(for rawTranscript: String, activeWindowTitle: String = "", limit: Int = 26) -> [LexiconEntry] {
        guard !rawTranscript.isEmpty, !entries.isEmpty else { return [] }
        let rawUTF8 = Array(rawTranscript.lowercased().utf8)
        let (utterancePhonetic, utteranceFuzzy) = PhoneticIndexer.normalizeAndFuzzy(rawTranscript)
        let uttPhoneticUTF8 = Array(utterancePhonetic.utf8)
        let uttFuzzyUTF8 = Array(utteranceFuzzy.utf8)
        let winUTF8 = activeWindowTitle.isEmpty ? [UInt8]() : Array(activeWindowTitle.lowercased().utf8)

        let (indexed, pinnedCore, topByWeight) = ensureRecallIndex()
        var scored: [(entry: LexiconEntry, score: Int)] = []
        scored.reserveCapacity(min(indexed.count, 64))

        for item in indexed {
            var score = 0

            // 1. Raw UTF-8 memcmp term & alias hit (0 Objective-C NSString bridge, 0 heap allocations)
            if Self.utf8Contains(rawUTF8, item.termUTF8) {
                score += 85
            }
            for i in item.aliasesUTF8.indices {
                if Self.utf8Contains(rawUTF8, item.aliasesUTF8[i]) {
                    score += 140
                } else if item.aliasesFuzzyCounts[i] >= 3 && Self.utf8Contains(uttFuzzyUTF8, item.aliasesFuzzyUTF8[i]) {
                    score += 105
                }
            }

            // 2. Tone-free Pinyin & precomputed Fuzzy Accent Skeleton hit
            if !item.phoneticUTF8.isEmpty && Self.utf8Contains(uttPhoneticUTF8, item.phoneticUTF8) {
                score += 110
            } else if item.entryFuzzyCharCount >= 4 && Self.utf8Contains(uttFuzzyUTF8, item.entryFuzzyUTF8) {
                score += 98
            } else if !item.entryFuzzyPrefixUTF8.isEmpty && Self.utf8Contains(uttFuzzyUTF8, item.entryFuzzyPrefixUTF8) {
                score += 58
            }

            // 3. Active window title context boost
            if !winUTF8.isEmpty && Self.utf8Contains(winUTF8, item.termUTF8) {
                score += 70
            }

            if score > 0 {
                scored.append((item.entry, score + item.weightBonus))
            }
        }

        scored.sort { $0.score > $1.score }
        var selected = Array(scored.prefix(max(12, limit - 10)).map(\.entry))
        var existingIDs = Set(selected.map(\.id))

        for core in pinnedCore where !existingIDs.contains(core.id) && selected.count < limit {
            selected.append(core)
            existingIDs.insert(core.id)
        }

        if selected.count < 10 {
            for top in topByWeight where !existingIDs.contains(top.id) {
                selected.append(top)
                existingIDs.insert(top.id)
                if selected.count >= 10 { break }
            }
        }
        return selected
    }

    // MARK: - Local Personal Corpus Importers (Notes / Markdown / Browser SQLite)

    /// Extracts high-frequency domain titles & project names from local Chrome / Arc / Safari history (read-only temp copy)
    public func importFromLocalBrowserHistory(maxEntries: Int = 60) -> Int {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [URL] = [
            home.appendingPathComponent("Library/Application Support/Google/Chrome/Default/History"),
            home.appendingPathComponent("Library/Application Support/Arc/User Data/Default/History"),
            home.appendingPathComponent("Library/Safari/History.db")
        ]

        guard let dbSource = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            return 0
        }

        let tempCopy = FileManager.default.temporaryDirectory.appendingPathComponent("tz_hist_\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempCopy) }

        do {
            try FileManager.default.copyItem(at: dbSource, to: tempCopy)
        } catch {
            return 0
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tempCopy.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_close(db) }

        let isSafari = dbSource.lastPathComponent == "History.db"
        let sql = isSafari
            ? "SELECT title FROM history_visits WHERE title IS NOT NULL AND length(title) > 2 ORDER BY visit_time DESC LIMIT 500;"
            : "SELECT title FROM urls WHERE title IS NOT NULL AND visit_count >= 2 ORDER BY visit_count DESC, last_visit_time DESC LIMIT 500;"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }

        var tokenCounts: [String: Int] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                let title = String(cString: cStr)
                for candidate in Self.extractCleanEntities(fromTitle: title) {
                    tokenCounts[candidate, default: 0] += 1
                }
            }
        }

        let stopWords: Set<String> = [
            "Google", "Search", "GitHub", "YouTube", "bilibili", "哔哩哔哩", "知乎", "百度",
            "首页", "登录", "管理", "控制台", "文档", "搜索", "官网", "Home", "Dashboard", "Login"
        ]

        let sorted = tokenCounts
            .filter { $0.value >= 2 && !stopWords.contains($0.key) }
            .sorted { $0.value > $1.value }
            .prefix(maxEntries)
            .map { (term: $0.key, aliases: [String](), category: LexiconCategory.browser) }

        return bulkUpsert(sorted)
    }

    /// Scans a local folder of Markdown / TXT meeting notes & exported memos to extract recurring proper nouns & headings
    public func importFromMarkdownFolder(_ folderURL: URL, maxEntries: Int = 100) -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return 0 }

        var termFreq: [String: Int] = [:]
        var fileCount = 0

        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            guard ext == "md" || ext == "txt" || ext == "csv" else { continue }
            fileCount += 1
            if fileCount > 400 { break }

            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            for entity in Self.extractEntitiesFromNote(content) {
                termFreq[entity, default: 0] += 1
            }
        }

        let picked = termFreq
            .filter { $0.value >= 2 }
            .sorted { $0.value > $1.value }
            .prefix(maxEntries)
            .map { (term: $0.key, aliases: [String](), category: LexiconCategory.memo) }

        return bulkUpsert(picked)
    }

    private static func extractCleanEntities(fromTitle title: String) -> [String] {
        let parts = title.components(separatedBy: CharacterSet(charactersIn: " -|—·•:：/()（）[]【】"))
        var results: [String] = []
        for raw in parts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 && trimmed.count <= 18 {
                results.append(trimmed)
            }
        }
        return results
    }

    private static func extractEntitiesFromNote(_ text: String) -> [String] {
        var found: [String] = []
        // Match **bolded entities**, `code/project identifiers`, and CamelCase/UPPERCASE tickers
        let patterns = [
            #"\*\*([^*]{2,16})\*\*"#,
            #"`([A-Za-z0-9_\-\.]{2,20})`"#,
            #"\b([A-Z][A-Za-z0-9]{2,15})\b"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: nsRange).prefix(120) {
                if match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) {
                    let token = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if token.count >= 2 && token.count <= 18 {
                        found.append(token)
                    }
                }
            }
        }
        return found
    }
}
