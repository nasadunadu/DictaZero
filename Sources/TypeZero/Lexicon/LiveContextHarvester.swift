import Foundation
import AppKit
import ApplicationServices

/// Aggressive yet strictly bounded Live Screen & Workspace Identifier Harvester.
/// - Runs strictly OFF the dictation hot path (on app switch / debounced background `.utility` queue).
/// - Strict resource ceilings: <= 40ms AX budget, <= 120 AX nodes, max 5 cached contexts, max 25 terms each (<2MB RAM).
/// - Strict privacy guard: NEVER inspects WeChat, QQ, password managers, secure fields, or user-excluded apps.
/// - Hot-path reads (`cachedTerms`) are O(1) NSLock memory lookups (<0.05ms).
public final class LiveContextHarvester: @unchecked Sendable {
    private struct CachedEntry {
        let bundleID: String
        let appName: String
        let windowTitle: String
        let terms: [String]
        let updatedAt: Date
    }

    private struct WorkspaceCacheEntry {
        let terms: [String]
        let updatedAt: Date
    }

    private let lock = NSLock()
    private var lruCache: [CachedEntry] = []
    private var workspaceCache: [String: WorkspaceCacheEntry] = [:]
    private var pendingDebounceTask: Task<Void, Never>? = nil

    private static let maxCachedContexts = 5
    private static let maxTermsPerContext = 25
    private static let maxWorkspaceCacheRoots = 4
    private static let workspaceTTLSeconds: TimeInterval = 60.0
    private static let contextTTLSeconds: TimeInterval = 90.0
    private static let axMaxNodes = 120
    private static let axMaxDepth = 5
    private static let axBudgetSeconds: TimeInterval = 0.040

    private static let identifierRegex: NSRegularExpression? = {
        // Matches:
        // 1. Source filenames (`PersonalLexiconStore.swift`, `server.js`, `package.json`)
        // 2. CamelCase identifiers (`AppState`, `PolishEngine`, `SceneDomain`)
        // 3. snake_case technical symbols (`rank_hotwords`, `kv_cache`)
        // 4. Uppercase acronyms (`MCP`, `JSON`, `JWT`, `SQLite`, `HTTP`)
        let pattern = #"(?<![A-Za-z0-9_])(?:[A-Za-z][A-Za-z0-9_+-]{1,28}\.(?:swift|ts|tsx|js|jsx|py|go|rs|java|kt|md|json|yaml|yml|sql|sh|html|css)|[A-Z][a-z]+[A-Z][A-Za-z0-9]{1,24}|[a-z]{2,12}_[a-z0-9_]{2,18}|[A-Z]{2,10})(?![A-Za-z0-9_])"#
        return try? NSRegularExpression(pattern: pattern)
    }()

    private static let noiseTokens: Set<String> = [
        "http", "https", "html", "true", "false", "null", "void", "self", "init", "func",
        "class", "struct", "enum", "import", "return", "public", "private", "static", "async", "await",
        "const", "export", "default", "module", "window", "document", "button", "label", "group", "scroll"
    ]

    public init() {}

    /// O(1) hot-path lookup (<0.05ms) returning pre-harvested live identifiers for the active app.
    public func cachedTerms(forBundleID bundleID: String, now: Date = Date()) -> [String] {
        let key = bundleID.lowercased()
        guard !key.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard let hit = lruCache.first(where: { $0.bundleID == key }),
              now.timeIntervalSince(hit.updatedAt) <= Self.contextTTLSeconds else {
            return []
        }
        return hit.terms
    }

    public func clearAllCaches() {
        lock.lock()
        lruCache.removeAll()
        workspaceCache.removeAll()
        pendingDebounceTask?.cancel()
        pendingDebounceTask = nil
        lock.unlock()
    }

    /// Schedules a debounced (1.1s) background harvest when the user switches active applications.
    public func scheduleBackgroundHarvest(
        pid: pid_t,
        bundleID: String,
        appName: String,
        userExcluded: [String],
        onCompleted: (@Sendable (_ appName: String, _ terms: [String]) -> Void)? = nil
    ) {
        guard !SceneContextClassifier.isPrivacyExcluded(
            bundleID: bundleID,
            appName: appName,
            userExcluded: userExcluded
        ) else {
            return
        }
        guard AXIsProcessTrusted() else { return }

        lock.lock()
        pendingDebounceTask?.cancel()
        let task = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard !Task.isCancelled, let self else { return }
            let result = self.harvestSynchronously(
                pid: pid,
                bundleID: bundleID,
                appName: appName,
                userExcluded: userExcluded
            )
            onCompleted?(appName, result)
        }
        pendingDebounceTask = task
        lock.unlock()
    }

    /// Performs bounded dual-channel harvest (AX visible identifiers + IDE workspace recent filenames).
    @discardableResult
    public func harvestSynchronously(
        pid: pid_t,
        bundleID: String,
        appName: String,
        userExcluded: [String]
    ) -> [String] {
        guard !SceneContextClassifier.isPrivacyExcluded(
            bundleID: bundleID,
            appName: appName,
            userExcluded: userExcluded
        ) else {
            return []
        }

        var collected: [String] = []
        var seen = Set<String>()
        func addTerm(_ raw: String) {
            guard collected.count < Self.maxTermsPerContext else { return }
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 2, clean.count <= 32 else { return }
            let lower = clean.lowercased()
            guard !seen.contains(lower), !Self.noiseTokens.contains(lower) else { return }
            seen.insert(lower)
            collected.append(clean)
        }

        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElem, 0.035)

        var windowTitle = ""
        var documentPath = ""
        var focusedWindow: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &focusedWindow) == .success,
           let winRef = focusedWindow,
           CFGetTypeID(winRef) == AXUIElementGetTypeID() {
            let win = unsafeBitCast(winRef, to: AXUIElement.self)

            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
               let title = titleRef as? String {
                windowTitle = title
                for id in Self.extractHighSignalIdentifiers(from: title, limit: 8) {
                    addTerm(id)
                }
            }

            var docRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXDocumentAttribute as CFString, &docRef) == .success,
               let docStr = docRef as? String {
                documentPath = docStr
            }

            // Channel A: Bounded shallow AX traversal of visible non-secure text nodes (<= 40ms, <= 120 nodes)
            let deadline = Date().addingTimeInterval(Self.axBudgetSeconds)
            var visited = 0
            var snippets: [String] = []
            snippets.reserveCapacity(32)
            Self.collectVisibleNonSecureText(
                from: win,
                depth: 0,
                visited: &visited,
                deadline: deadline,
                into: &snippets
            )
            if !snippets.isEmpty {
                let joined = snippets.joined(separator: " ")
                for id in Self.extractHighSignalIdentifiers(from: joined, limit: 16) {
                    addTerm(id)
                }
            }
        }

        // Channel B: Active IDE Workspace file/module harvester (only for `.coding` domain, 60s TTL cache)
        let domain = SceneContextClassifier.classifyDomain(bundleID: bundleID, appName: appName, windowTitle: windowTitle)
        if domain == .coding {
            if let root = Self.resolveWorkspaceRoot(documentPath: documentPath, windowTitle: windowTitle) {
                for sym in harvestWorkspaceIdentifiers(at: root) {
                    addTerm(sym)
                }
            }
        }

        storeInLRU(bundleID: bundleID, appName: appName, windowTitle: windowTitle, terms: collected)
        return collected
    }

    /// Pure identifier extractor (unit-testable, zero prose retention).
    public static func extractHighSignalIdentifiers(from rawText: String, limit: Int = 20) -> [String] {
        guard !rawText.isEmpty, let regex = identifierRegex else { return [] }
        let bounded = String(rawText.prefix(6000))
        let nsRange = NSRange(bounded.startIndex..<bounded.endIndex, in: bounded)
        var out: [String] = []
        var seen = Set<String>()

        for match in regex.matches(in: bounded, range: nsRange) {
            guard out.count < limit else { break }
            guard let r = Range(match.range, in: bounded) else { continue }
            let raw = String(bounded[r])
            // If it's a source filename like `PersonalLexiconStore.swift`, keep BOTH stem and filename if concise
            let stem: String
            if let dotIdx = raw.lastIndex(of: ".") {
                stem = String(raw[..<dotIdx])
            } else {
                stem = raw
            }
            for candidate in [raw, stem] where candidate.count >= 3 && candidate.count <= 32 {
                let lower = candidate.lowercased()
                guard !seen.contains(lower), !noiseTokens.contains(lower) else { continue }
                seen.insert(lower)
                out.append(candidate)
                if out.count >= limit { break }
            }
        }
        return out
    }

    private func storeInLRU(bundleID: String, appName: String, windowTitle: String, terms: [String]) {
        let key = bundleID.lowercased()
        let entry = CachedEntry(
            bundleID: key,
            appName: appName,
            windowTitle: windowTitle,
            terms: terms,
            updatedAt: Date()
        )
        lock.lock()
        lruCache.removeAll { $0.bundleID == key }
        lruCache.insert(entry, at: 0)
        if lruCache.count > Self.maxCachedContexts {
            lruCache = Array(lruCache.prefix(Self.maxCachedContexts))
        }
        lock.unlock()
    }

    private static func collectVisibleNonSecureText(
        from elem: AXUIElement,
        depth: Int,
        visited: inout Int,
        deadline: Date,
        into snippets: inout [String]
    ) {
        guard depth <= axMaxDepth, visited < axMaxNodes, Date() < deadline else { return }
        visited += 1

        var roleRef: CFTypeRef?
        let role: String = {
            if AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &roleRef) == .success,
               let r = roleRef as? String {
                return r
            }
            return ""
        }()
        if role == "AXSecureTextField" || role == "AXMenuBar" || role == "AXMenu" {
            return
        }
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let sub = subroleRef as? String,
           sub == "AXSecureTextField" {
            return
        }

        if role == "AXStaticText" || role == "AXTextArea" || role == "AXTextField" || role == "AXHeading" || role == "AXTab" {
            var valRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXValueAttribute as CFString, &valRef) == .success,
               let text = valRef as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count >= 3 {
                    snippets.append(String(trimmed.prefix(240)))
                }
            } else {
                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(elem, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let title = titleRef as? String,
                   title.count >= 3 {
                    snippets.append(String(title.prefix(120)))
                }
            }
        }

        guard snippets.count < 36, depth < axMaxDepth else { return }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AnyObject] else {
            return
        }

        for child in children.prefix(24) {
            guard visited < axMaxNodes, Date() < deadline else { break }
            guard CFGetTypeID(child) == AXUIElementGetTypeID() else { continue }
            let axChild = unsafeBitCast(child, to: AXUIElement.self)
            collectVisibleNonSecureText(
                from: axChild,
                depth: depth + 1,
                visited: &visited,
                deadline: deadline,
                into: &snippets
            )
        }
    }

    /// Resolves a local code repository root from AXDocument URL or IDE window title project name.
    public static func resolveWorkspaceRoot(documentPath: String, windowTitle: String) -> URL? {
        let fm = FileManager.default
        if !documentPath.isEmpty {
            let fileURL = documentPath.hasPrefix("file://")
                ? URL(string: documentPath)
                : URL(fileURLWithPath: documentPath)
            if var cursor = fileURL?.deletingLastPathComponent() {
                for _ in 0..<6 {
                    if fm.fileExists(atPath: cursor.appendingPathComponent(".git").path)
                        || fm.fileExists(atPath: cursor.appendingPathComponent("Package.swift").path)
                        || fm.fileExists(atPath: cursor.appendingPathComponent("package.json").path) {
                        return cursor
                    }
                    let parent = cursor.deletingLastPathComponent()
                    if parent.path == cursor.path { break }
                    cursor = parent
                }
            }
        }

        guard !windowTitle.isEmpty else { return nil }
        let titleParts = windowTitle
            .components(separatedBy: CharacterSet(charactersIn: " —-|/\\:()[]"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && $0.count <= 32 }

        let home = fm.homeDirectoryForCurrentUser
        let searchParents = [
            home.appendingPathComponent("Downloads", isDirectory: true),
            home.appendingPathComponent("Projects", isDirectory: true),
            home.appendingPathComponent("Developer", isDirectory: true),
            home.appendingPathComponent("Code", isDirectory: true),
            home.appendingPathComponent("agent", isDirectory: true)
        ]

        for part in titleParts {
            for parent in searchParents {
                let candidate = parent.appendingPathComponent(part, isDirectory: true)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                    if fm.fileExists(atPath: candidate.appendingPathComponent(".git").path)
                        || fm.fileExists(atPath: candidate.appendingPathComponent("Package.swift").path)
                        || fm.fileExists(atPath: candidate.appendingPathComponent("package.json").path) {
                        return candidate
                    }
                }
            }
        }
        return nil
    }

    /// Scans top-level & recently modified source filenames inside a workspace (60s TTL cache, <5ms).
    public func harvestWorkspaceIdentifiers(at rootURL: URL, now: Date = Date()) -> [String] {
        let key = rootURL.path
        lock.lock()
        if let cached = workspaceCache[key], now.timeIntervalSince(cached.updatedAt) <= Self.workspaceTTLSeconds {
            let terms = cached.terms
            lock.unlock()
            return terms
        }
        lock.unlock()

        let fm = FileManager.default
        let sourceExts: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "py", "go", "rs", "kt", "java", "vue", "svelte"]
        let skipDirs: Set<String> = [".git", ".build", ".build-test", ".worktrees", "node_modules", "Vendor", "build.noindex", "dist", "target", ".next"]

        var datedFiles: [(name: String, mtime: Date)] = []
        var moduleNames: [String] = [rootURL.lastPathComponent]

        func scanDir(_ dir: URL, depth: Int) {
            guard depth <= 3, datedFiles.count < 120 else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in items.prefix(40) {
                let name = item.lastPathComponent
                guard !skipDirs.contains(name) else { continue }
                let rv = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                if rv?.isDirectory == true {
                    if depth <= 2 && name.count >= 3 && name.count <= 22 {
                        moduleNames.append(name)
                    }
                    scanDir(item, depth: depth + 1)
                } else if sourceExts.contains(item.pathExtension.lowercased()) {
                    let stem = item.deletingPathExtension().lastPathComponent
                    if stem.count >= 3 && stem.count <= 24 {
                        datedFiles.append((stem, rv?.contentModificationDate ?? .distantPast))
                    }
                }
            }
        }

        scanDir(rootURL, depth: 0)
        datedFiles.sort { $0.mtime > $1.mtime }

        var out: [String] = []
        var seen = Set<String>()
        for candidate in moduleNames.prefix(6) + datedFiles.prefix(16).map(\.name) {
            let clean = candidate.replacingOccurrences(of: "+", with: " ")
            for part in clean.split(separator: " ").map(String.init) where part.count >= 3 && part.count <= 24 {
                let lower = part.lowercased()
                guard !seen.contains(lower), !Self.noiseTokens.contains(lower) else { continue }
                seen.insert(lower)
                out.append(part)
                if out.count >= 18 { break }
            }
            if out.count >= 18 { break }
        }

        lock.lock()
        if workspaceCache.count >= Self.maxWorkspaceCacheRoots {
            workspaceCache.removeAll()
        }
        workspaceCache[key] = WorkspaceCacheEntry(terms: out, updatedAt: now)
        lock.unlock()
        return out
    }
}
