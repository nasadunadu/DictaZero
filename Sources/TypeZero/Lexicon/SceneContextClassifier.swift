import Foundation

/// 3-Level Context Classifier (Site/Box -> App Bundle/Name -> SceneDomain fallback) + Privacy Guard.
/// Strictly honors non-negotiable privacy exclusions (WeChat, QQ, password managers, banking apps).
public enum SceneContextClassifier {
    private static let browserHints: [String] = [
        "com.google.chrome", "com.apple.safari", "company.thebrowser.browser",
        "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.browser",
        "com.operasoftware.opera", "com.vivaldi.vivaldi", "chrome", "safari", "arc", "edge", "firefox", "brave"
    ]

    private static let codingAppHints: [String] = [
        "antigravity", "cursor", "vscode", "com.microsoft.vscode", "com.apple.dt.xcode", "xcode",
        "dev.zed.zed", "zed", "windsurf", "com.exafunction.windsurf", "jetbrains", "intellij",
        "pycharm", "webstorm", "goland", "clion", "sublime", "neovim", "vim", "emacs",
        "com.apple.terminal", "iterm", "warp", "ghostty", "alacritty", "kitty", "hyper", "codex", "claude"
    ]

    private static let productAppHints: [String] = [
        "notion", "obsidian", "craft", "typora", "bear", "com.apple.notes", "备忘录",
        "com.apple.iwork.pages", "microsoft.word", "figma", "sketch", "linear", "jira",
        "confluence", "ulysses", "logseq", "roam", "feishu docs", "wps", "keynote", "powerpoint"
    ]

    private static let chatAppHints: [String] = [
        "wechat", "xinwechat", "微信", "com.tencent.qq", "qq",
        "feishu", "lark", "飞书", "slack", "discord", "telegram",
        "com.apple.mobilesms", "messages", "信息", "whatsapp", "dingtalk", "钉钉", "wecom", "企业微信"
    ]

    private static let codingSiteRules: [(needle: String, tag: String)] = [
        ("github", "github"),
        ("gitlab", "gitlab"),
        ("stack overflow", "stackoverflow"),
        ("stackoverflow", "stackoverflow"),
        ("localhost", "localhost"),
        ("127.0.0.1", "localhost"),
        ("vercel", "vercel"),
        ("supabase", "supabase"),
        ("cloudflare", "cloudflare"),
        ("aws console", "aws"),
        ("aliyun", "aliyun"),
        ("阿里云", "aliyun"),
        ("claude", "claude-web"),
        ("chatgpt", "chatgpt"),
        ("gemini", "gemini-web"),
        ("aistudio", "aistudio"),
        ("deepseek", "deepseek-web"),
        ("huggingface", "huggingface"),
        ("npm", "npm"),
        ("mdn", "mdn"),
        ("devtools", "devtools")
    ]

    private static let productSiteRules: [(needle: String, tag: String)] = [
        ("飞书文档", "feishu-doc"),
        ("云文档", "cloud-doc"),
        ("notion", "notion-web"),
        ("google docs", "google-docs"),
        ("docs.google", "google-docs"),
        ("figma", "figma-web"),
        ("语雀", "yuque"),
        ("石墨", "shimo"),
        ("confluence", "confluence"),
        ("jira", "jira"),
        ("linear", "linear"),
        ("gmail", "gmail"),
        ("outlook", "outlook-web"),
        ("prd", "prd-doc")
    ]

    private static let chatSiteRules: [(needle: String, tag: String)] = [
        ("小红书", "xiaohongshu"),
        ("微博", "weibo"),
        ("x /", "x-social"),
        ("twitter", "x-social"),
        ("discord", "discord-web"),
        ("slack", "slack-web"),
        ("telegram", "telegram-web"),
        ("whatsapp", "whatsapp-web"),
        ("知乎", "zhihu"),
        ("即刻", "jike")
    ]

    /// Hardcoded non-negotiable privacy exclusions for Live Screen / AX Harvesting.
    /// WeChat / QQ / Password Managers / Keychain MUST NEVER have their UI trees traversed.
    public static let builtInPrivacyExcludedHints: [String] = [
        "wechat", "xinwechat", "微信",
        "com.tencent.qq", "com.tencent.weworkmac",
        "1password", "agilebits", "bitwarden", "keepass", "lastpass", "dashlane",
        "com.apple.keychainaccess", "com.apple.passwords", "passwords", "钥匙串"
    ]

    public static func isBrowser(bundleID: String, appName: String) -> Bool {
        let lower = (bundleID + " " + appName).lowercased()
        return browserHints.contains(where: { lower.contains($0) })
    }

    /// Extracts a sanitized, privacy-safe site category hint from browser window titles.
    public static func extractSiteHint(bundleID: String, appName: String, windowTitle: String) -> String {
        guard !windowTitle.isEmpty, isBrowser(bundleID: bundleID, appName: appName) else {
            return ""
        }
        let lower = windowTitle.lowercased()
        for rule in codingSiteRules where lower.contains(rule.needle) { return rule.tag }
        for rule in productSiteRules where lower.contains(rule.needle) { return rule.tag }
        for rule in chatSiteRules where lower.contains(rule.needle) { return rule.tag }
        return ""
    }

    /// Classifies the current foreground target into a `SceneDomain` using 3-level fallback:
    /// Level 1: Browser/site hint -> Level 2: App bundle/name -> Level 3: `.general`.
    public static func classifyDomain(
        bundleID: String,
        appName: String,
        windowTitle: String = "",
        siteHint: String = ""
    ) -> SceneDomain {
        let resolvedSite = siteHint.isEmpty ? extractSiteHint(bundleID: bundleID, appName: appName, windowTitle: windowTitle) : siteHint
        if !resolvedSite.isEmpty {
            if codingSiteRules.contains(where: { $0.tag == resolvedSite }) { return .coding }
            if productSiteRules.contains(where: { $0.tag == resolvedSite }) { return .product }
            if chatSiteRules.contains(where: { $0.tag == resolvedSite }) { return .chat }
        }

        let lower = (bundleID + " " + appName).lowercased()
        let titleLower = windowTitle.lowercased()

        // Explicit Feishu Docs inside Feishu desktop app should route to `.product` rather than `.chat`
        if (lower.contains("feishu") || lower.contains("lark") || lower.contains("飞书")),
           (titleLower.contains("文档") || titleLower.contains("知识库") || titleLower.contains("doc") || titleLower.contains("wiki")) {
            return .product
        }

        if codingAppHints.contains(where: { lower.contains($0) }) { return .coding }
        if chatAppHints.contains(where: { lower.contains($0) }) { return .chat }
        if productAppHints.contains(where: { lower.contains($0) }) { return .product }

        // Window-title heuristic fallback (e.g. Electron wrappers or code editors with `.swift` / `.ts` in title)
        if titleLower.contains(".swift") || titleLower.contains(".ts") || titleLower.contains(".py")
            || titleLower.contains(".rs") || titleLower.contains(".go") || titleLower.contains("terminal") {
            return .coding
        }

        return .general
    }

    /// Infers a reasonable `SceneDomain` from a legacy `LexiconCategory` when `entry.domains` is empty.
    public static func inferredCategoryDomain(for category: LexiconCategory) -> SceneDomain? {
        switch category {
        case .project: return .coding
        case .finance, .memo: return .product
        case .person: return .chat
        case .browser, .autoLearned: return nil
        }
    }

    /// Returns `true` if live screen/workspace harvesting MUST NOT touch this application.
    public static func isPrivacyExcluded(
        bundleID: String,
        appName: String,
        userExcluded: [String] = []
    ) -> Bool {
        let lowerBundle = bundleID.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerName = appName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = lowerBundle + " " + lowerName
        if combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if builtInPrivacyExcludedHints.contains(where: { combined.contains($0) }) {
            return true
        }
        for rawItem in userExcluded {
            let needle = rawItem.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { continue }
            if lowerBundle == needle || lowerName == needle || combined.contains(needle) {
                return true
            }
        }
        return false
    }

    /// Detects whether recent conversation snippets clearly carry coding/technical intent
    /// (enables temporary cross-scene term bridging when talking tech inside a chat app).
    public static func hasRecentCodingTopicBridge(_ recentTexts: [String]) -> Bool {
        let joined = recentTexts.joined(separator: " ")
        guard joined.count >= 6 else { return false }
        let lower = joined.lowercased()
        let techSignals = [
            "api", "pr", "git", "worktree", "swift", "python", "react", "docker", "json",
            "token", "prompt", "mcp", "cursor", "claude", "bug", "deploy", "commit",
            "build", "merge", "branch", "xcode", "sqlite", "webhook", "ci/cd", "代码", "接口", "发版", "报错", "分支", "线程"
        ]
        var hits = 0
        for signal in techSignals where lower.contains(signal) {
            hits += 1
            if hits >= 2 { return true }
        }
        // Check CamelCase or file-extension identifiers (e.g. `AppState.swift`, `PersonalLexiconStore`)
        if let regex = try? NSRegularExpression(pattern: #"\b(?:[A-Z][a-z]+[A-Z][A-Za-z0-9]*|[A-Za-z0-9_]+\.(?:swift|ts|tsx|js|py|go|rs|json|md))\b"#) {
            let range = NSRange(joined.startIndex..<joined.endIndex, in: joined)
            if regex.numberOfMatches(in: joined, range: range) >= 1 {
                return true
            }
        }
        return false
    }
}
