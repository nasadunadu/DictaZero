import Foundation
import CryptoKit
import AppKit

public struct MacOSReleaseAsset: Codable, Equatable, Sendable {
    public let version: String?
    public let tag: String?
    public let dmgUrl: String
    public let fallbackDmgUrl: String?
    public let fileName: String?
    public let sizeBytes: Int64?
    public let sha256: String?

    public init(
        dmgUrl: String,
        fallbackDmgUrl: String? = nil,
        fileName: String? = nil,
        sizeBytes: Int64? = nil,
        sha256: String? = nil,
        version: String? = nil,
        tag: String? = nil
    ) {
        self.version = version
        self.tag = tag
        self.dmgUrl = dmgUrl
        self.fallbackDmgUrl = fallbackDmgUrl
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}

public struct AppVersionManifest: Codable, Equatable, Sendable {
    public let ok: Bool
    public let version: String
    public let tag: String
    public let name: String?
    public let publishedAt: String?
    public let releaseNotes: String?
    public let releaseUrl: String?
    public let macos: MacOSReleaseAsset?

    public init(
        ok: Bool,
        version: String,
        tag: String,
        name: String? = nil,
        publishedAt: String? = nil,
        releaseNotes: String? = nil,
        releaseUrl: String? = nil,
        macos: MacOSReleaseAsset? = nil
    ) {
        self.ok = ok
        self.version = version
        self.tag = tag
        self.name = name
        self.publishedAt = publishedAt
        self.releaseNotes = releaseNotes
        self.releaseUrl = releaseUrl
        self.macos = macos
    }

    /// Resolves the macOS-specific release version when the manifest carries per-platform assets,
    /// preventing a Windows-only release bump from falsely prompting or reinstalling an older macOS DMG.
    public var effectiveMacOSVersion: String {
        let macVer = macos?.version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return macVer.isEmpty ? version : macVer
    }

    public var effectiveMacOSTag: String {
        let macTag = macos?.tag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return macTag.isEmpty ? tag : macTag
    }
}

public enum AppUpdaterError: LocalizedError, Sendable {
    case invalidURL
    case downloadFailed(String)
    case checksumMismatch(expected: String, actual: String)
    case mountFailed(String)
    case appNotFoundInDMG
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "更新包下载地址无效"
        case .downloadFailed(let msg):
            return "下载更新包失败：\(msg)"
        case .checksumMismatch:
            return "安装包 SHA-256 校验未通过，已中止更新以保护安全"
        case .mountFailed(let msg):
            return "挂载安装包失败：\(msg)"
        case .appNotFoundInDMG:
            return "安装包内未找到应用主程序"
        case .installFailed(let msg):
            return "替换安装失败：\(msg)"
        }
    }
}

public enum AppUpdater {
    public static let compiledVersion = "0.7.10"
    public static let versionEndpoint = "\(CloudAuthClient.baseURL)/api/version"

    public static var currentAppVersion: String {
        if let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            let trimmed = short.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return compiledVersion
    }

    /// SemVer 2.0.0 §11 compliant comparator:
    /// - Compares numeric core parts first (`0.6.10 > 0.6.9`);
    /// - Rejects empty or non-numeric garbage strings safely (`false`);
    /// - Honours pre-release precedence (`0.6.18 > 0.6.18-beta.1`, `0.6.18-beta.2 > 0.6.18-beta.1`).
    public static func isNewerVersion(_ remote: String, than current: String) -> Bool {
        struct ParsedSemVer {
            let numbers: [Int]
            let preRelease: [String]
        }
        func parse(_ raw: String) -> ParsedSemVer? {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            let withoutBuild = cleaned.split(separator: "+", maxSplits: 1).first.map(String.init) ?? cleaned
            guard !withoutBuild.isEmpty else { return nil }
            let dashParts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let coreTokens = dashParts[0].split(separator: ".", omittingEmptySubsequences: false)
            guard !coreTokens.isEmpty else { return nil }
            var nums: [Int] = []
            for tok in coreTokens {
                guard let n = Int(tok), n >= 0 else { return nil }
                nums.append(n)
            }
            let pre = dashParts.count > 1 && !dashParts[1].isEmpty
                ? dashParts[1].split(separator: ".").map(String.init)
                : []
            return ParsedSemVer(numbers: nums, preRelease: pre)
        }
        guard let r = parse(remote), let c = parse(current) else { return false }
        let count = max(r.numbers.count, c.numbers.count)
        for i in 0..<count {
            let rv = i < r.numbers.count ? r.numbers[i] : 0
            let cv = i < c.numbers.count ? c.numbers[i] : 0
            if rv != cv { return rv > cv }
        }
        // Equal numeric core: stable release (empty preRelease) > pre-release (`0.6.18 > 0.6.18-beta.1`)
        if r.preRelease.isEmpty && c.preRelease.isEmpty { return false }
        if r.preRelease.isEmpty { return true }
        if c.preRelease.isEmpty { return false }
        let preCount = max(r.preRelease.count, c.preRelease.count)
        for i in 0..<preCount {
            if i >= r.preRelease.count { return false }
            if i >= c.preRelease.count { return true }
            let rp = r.preRelease[i], cp = c.preRelease[i]
            if rp == cp { continue }
            if let rn = Int(rp), let cn = Int(cp) { return rn > cn }
            return rp > cp
        }
        return false
    }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15.0
        cfg.timeoutIntervalForResource = 180.0
        return URLSession(configuration: cfg)
    }()

    public static func fetchLatestManifest(forceRefresh: Bool = false, waitSync: Bool = false) async throws -> AppVersionManifest {
        var queryItems: [String] = []
        if forceRefresh { queryItems.append("refresh=1") }
        if waitSync { queryItems.append("sync=1") }
        let urlStr = queryItems.isEmpty ? versionEndpoint : "\(versionEndpoint)?\(queryItems.joined(separator: "&"))"
        guard let url = URL(string: urlStr) else {
            throw AppUpdaterError.invalidURL
        }
        let (data, resp) = try await session.data(from: url)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw AppUpdaterError.downloadFailed("版本服务返回 HTTP \(code)")
        }
        return try JSONDecoder().decode(AppVersionManifest.self, from: data)
    }

    public static func isValidSHA256(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              trimmed.count == 64 else {
            return false
        }
        return trimmed.allSatisfy(\.isHexDigit)
    }

    /// Downloads the notarized DMG, verifies SHA-256, extracts `TypeZero.app`, swaps in-place safely
    /// (moving old `.app` into `~/.Trash`), and relaunches the updated app automatically!
    public static func downloadAndInstallMacOSUpdate(
        manifest: AppVersionManifest,
        urlSession: URLSession? = nil,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> Bool {
        guard let macAsset = manifest.macos else {
            throw AppUpdaterError.invalidURL
        }
        // Fail-closed BEFORE downloading 20MB DMG: reject missing/malformed SHA-256 upfront.
        guard isValidSHA256(macAsset.sha256),
              let expectedSha = macAsset.sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            throw AppUpdaterError.downloadFailed("更新清单缺少有效的 SHA-256 校验值，已中止安装")
        }
        var candidateURLs: [String] = []
        for raw in [macAsset.dmgUrl, macAsset.fallbackDmgUrl ?? ""] {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && !candidateURLs.contains(clean) {
                candidateURLs.append(clean)
            }
        }
        guard !candidateURLs.isEmpty else {
            throw AppUpdaterError.invalidURL
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TypeZero-Update-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let effectiveTag = manifest.effectiveMacOSTag
        let fileName = macAsset.fileName ?? "DictaZero-\(effectiveTag)-macOS-arm64.dmg"
        let dmgURL = workDir.appendingPathComponent(fileName)

        onProgress(0.04, "正在连接高速下载节点…")
        var lastDownloadErr: Error = AppUpdaterError.downloadFailed("无可用下载节点")
        var downloadedAndVerified = false
        for (idx, rawUrl) in candidateURLs.enumerated() {
            guard let remoteURL = URL(string: rawUrl) else { continue }
            do {
                try await streamDownload(
                    from: remoteURL,
                    to: dmgURL,
                    expectedSize: macAsset.sizeBytes ?? 0,
                    urlSession: urlSession ?? session,
                    onProgress: onProgress
                )
                // Mandatory SHA-256 verification INSIDE mirror loop so a corrupted/stale primary CDN file
                // automatically fails over to the secondary GitHub/mirror URL before giving up!
                onProgress(0.84, "正在校验 Apple 公证安装包完整性 (SHA-256)…")
                let actualSha = try computeSHA256(fileURL: dmgURL)
                if actualSha != expectedSha {
                    try? FileManager.default.trashItem(at: dmgURL, resultingItemURL: nil)
                    throw AppUpdaterError.checksumMismatch(expected: expectedSha, actual: actualSha)
                }
                downloadedAndVerified = true
                break
            } catch {
                lastDownloadErr = error
                if idx + 1 < candidateURLs.count {
                    onProgress(0.06, "主节点异常，自动切换备用高速线路…")
                }
            }
        }
        guard downloadedAndVerified else {
            throw lastDownloadErr
        }

        // Resolve writable .app install destination
        let targetAppURL = resolveWritableTargetAppURL()
        guard let targetAppURL else {
            // Fallback: open DMG directly if running outside a writable Applications bundle
            onProgress(1.0, "安装包已下载就绪，正在打开安装镜像…")
            await MainActor.run {
                _ = NSWorkspace.shared.open(dmgURL)
            }
            return false
        }

        onProgress(0.88, "正在静默挂载并解包新版本…")
        let mountDir = workDir.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)

        let attachRes = try runProcess(
            "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path, "-quiet"]
        )
        guard attachRes.status == 0 else {
            throw AppUpdaterError.mountFailed(attachRes.stderr.isEmpty ? "exit \(attachRes.status)" : attachRes.stderr)
        }
        var isMounted = true
        defer {
            if isMounted {
                _ = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-quiet", "-force"])
            }
        }

        let mountedApp = mountDir.appendingPathComponent("TypeZero.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: mountedApp.path) else {
            throw AppUpdaterError.appNotFoundInDMG
        }

        onProgress(0.94, "正在准备并校验新版本 \(L10n.t("brand.name")) \(effectiveTag)…")
        let stagedApp = workDir.appendingPathComponent("TypeZero.app", isDirectory: true)
        let dittoRes = try runProcess("/usr/bin/ditto", arguments: [mountedApp.path, stagedApp.path])
        guard dittoRes.status == 0 else {
            throw AppUpdaterError.installFailed("解包失败（ditto exit \(dittoRes.status)）")
        }

        // Detach DMG BEFORE verifying & spawning swap script so hdiutil never delays app termination or relaunch.
        _ = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-quiet", "-force"])
        isMounted = false

        // Independent publisher signature, TeamIdentifier, BundleID, and version verification BEFORE replacing /Applications/TypeZero.app
        try verifyStagedAppBundleIdentity(
            stagedAppURL: stagedApp,
            expectedVersion: manifest.effectiveMacOSVersion
        )

        onProgress(0.98, "正在切换至 \(effectiveTag) 并自动重启…")
        try launchDetachedSwapAndRelaunch(stagedApp: stagedApp, targetApp: targetAppURL, parentPID: ProcessInfo.processInfo.processIdentifier)
        return true
    }

    public static func currentBundleTeamIdentifier(bundleURL: URL = Bundle.main.bundleURL) -> String? {
        guard bundleURL.pathExtension == "app" else { return nil }
        guard let res = try? runProcess("/usr/bin/codesign", arguments: ["-dv", "--verbose=2", bundleURL.path]),
              res.status == 0 else {
            return nil
        }
        let combined = res.stderr + "\n" + res.stdout
        for line in combined.components(separatedBy: .newlines) where line.hasPrefix("TeamIdentifier=") {
            let team = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !team.isEmpty && team != "not set" {
                return team
            }
        }
        return nil
    }

    public static func verifyStagedAppBundleIdentity(
        stagedAppURL: URL,
        expectedVersion: String,
        expectedBundleID: String = Bundle.main.bundleIdentifier ?? "io.github.typezero.macos",
        requiredTeamID: String? = currentBundleTeamIdentifier(),
        requireValidCodeSignature: Bool = true
    ) throws {
        let infoPlistURL = stagedAppURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw AppUpdaterError.installFailed("新版本缺少有效的 Info.plist 元数据")
        }
        let stagedBundleID = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanExpectedBundle = expectedBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedBundleIDs: Set<String> = Set([cleanExpectedBundle, "io.github.typezero.macos"].filter { !$0.isEmpty })
        guard allowedBundleIDs.contains(stagedBundleID) else {
            throw AppUpdaterError.installFailed("安装包 Bundle ID 不匹配（\(stagedBundleID)）")
        }

        let stagedVer = (plist["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanExpectedVer = expectedVersion.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let cleanStagedVer = stagedVer.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard !cleanStagedVer.isEmpty,
              cleanStagedVer == cleanExpectedVer || (!isNewerVersion(cleanExpectedVer, than: cleanStagedVer) && !isNewerVersion(cleanStagedVer, than: cleanExpectedVer)) else {
            throw AppUpdaterError.installFailed("安装包内置版本号（\(stagedVer)）与清单版本（\(expectedVersion)）不一致")
        }

        if requireValidCodeSignature {
            let cleanTeam = requiredTeamID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !cleanTeam.isEmpty {
                let stagedTeam = currentBundleTeamIdentifier(bundleURL: stagedAppURL) ?? ""
                guard stagedTeam == cleanTeam else {
                    throw AppUpdaterError.installFailed("新版本开发者签名团队（\(stagedTeam.isEmpty ? "未签名" : stagedTeam)）与当前应用不一致")
                }
            }
            let verifyArgs = buildCodesignVerifyArguments(
                stagedAppPath: stagedAppURL.path,
                requiredTeamID: cleanTeam
            )
            let verifyRes = try runProcess("/usr/bin/codesign", arguments: verifyArgs)
            guard verifyRes.status == 0 else {
                throw AppUpdaterError.installFailed("新版本代码签名或 Apple 开发者证书链校验未通过，已拒绝替换")
            }
        }
    }

    public static func buildCodesignVerifyArguments(
        stagedAppPath: String,
        requiredTeamID: String?
    ) -> [String] {
        var args = ["--verify", "--deep", "--strict"]
        if let rawTeam = requiredTeamID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTeam.isEmpty,
           rawTeam.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            args.append("-R=anchor apple generic and certificate leaf[subject.OU] = \"\(rawTeam)\"")
        }
        args.append(stagedAppPath)
        return args
    }

    public static var updaterLogURL: URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("TypeZero", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("updater.log")
    }

    /// Trims `updater.log` when >64KB and cleans expired `TypeZero-Update-*` staging directories (>24h)
    /// so repeated auto-updates never accumulate stale DMG/app copies on users' Macs.
    public static func cleanupStaleUpdateStagingDirectories(
        in baseDir: URL = FileManager.default.temporaryDirectory,
        maxAgeSeconds: TimeInterval = 24 * 3600,
        now: Date = Date()
    ) {
        let fm = FileManager.default
        if let logURL = updaterLogURL,
           let attrs = try? fm.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? UInt64,
           size > 65_536 {
            try? Data().write(to: logURL, options: .atomic)
        }
        guard let items = try? fm.contentsOfDirectory(
            at: baseDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in items where url.lastPathComponent.hasPrefix("TypeZero-Update-") {
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            let mtime = vals?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(mtime) >= maxAgeSeconds {
                try? fm.removeItem(at: url)
            }
        }
    }

    private static func resolveWritableTargetAppURL() -> URL? {
        let bundleURL = Bundle.main.bundleURL
        let fm = FileManager.default
        if bundleURL.pathExtension == "app" {
            let parent = bundleURL.deletingLastPathComponent()
            if fm.isWritableFile(atPath: parent.path) && !bundleURL.path.contains("/AppTranslocation/") {
                return bundleURL
            }
        }
        let standardApps = URL(fileURLWithPath: "/Applications/TypeZero.app")
        if fm.fileExists(atPath: standardApps.path) && fm.isWritableFile(atPath: "/Applications") {
            return standardApps
        }
        return nil
    }

    private static func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func buildSwapAndRelaunchScript(
        stagedAppPath: String,
        targetAppPath: String,
        parentPID: Int32,
        logPath: String
    ) -> String {
        let workDirPath = (stagedAppPath as NSString).deletingLastPathComponent
        let backupAppPath = (workDirPath as NSString).appendingPathComponent("TypeZero-old.app")
        return """
        #!/bin/sh
        PID=\(parentPID)
        TARGET=\(shellSingleQuoted(targetAppPath))
        STAGED=\(shellSingleQuoted(stagedAppPath))
        BACKUP=\(shellSingleQuoted(backupAppPath))
        LOG=\(shellSingleQuoted(logPath))

        log() {
          printf '[%s] %s\\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$LOG" 2>/dev/null || true
        }

        log "update helper started pid=$PID target=$TARGET"

        # Wait for the running app to exit cleanly; gently escalate if SwiftUI/MenuBarExtra stalls termination.
        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 80 ]; do
          if [ "$i" -eq 16 ]; then
            log "parent pid=$PID still alive after 4s, sending SIGTERM"
            kill -TERM "$PID" 2>/dev/null || true
          elif [ "$i" -eq 32 ]; then
            log "parent pid=$PID still alive after 8s, sending SIGKILL"
            kill -KILL "$PID" 2>/dev/null || true
          fi
          sleep 0.25
          i=$((i + 1))
        done

        # Move existing bundle into our writable staging directory (NEVER mv directly into ~/.Trash which fails macOS TCC!)
        if [ -d "$TARGET" ]; then
          if ! mv "$TARGET" "$BACKUP" 2>>"$LOG"; then
            log "ERROR: failed to move existing bundle to backup"
            exit 1
          fi
        fi

        if ! mv "$STAGED" "$TARGET" 2>>"$LOG"; then
          log "ERROR: failed to install staged bundle, rolling back"
          if [ -d "$BACKUP" ]; then
            mv "$BACKUP" "$TARGET" 2>>"$LOG" || true
          fi
          exit 1
        fi

        /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
        sleep 0.35

        log "launching updated app: $TARGET"
        /usr/bin/open -n "$TARGET" 2>>"$LOG" || true

        # Literal fixed-string process probe (never treat $TARGET as a regex, which breaks on paths like "TypeZero (1).app"!)
        is_target_alive() {
          /bin/ps -ax -o comm= 2>/dev/null | /usr/bin/grep -Fx "$TARGET/Contents/MacOS/TypeZero" >/dev/null 2>&1
        }

        sleep 1.5
        if ! is_target_alive; then
          log "first launch check missed running process, retrying open"
          /usr/bin/open "$TARGET" 2>>"$LOG" || true
          sleep 1.5
        fi

        # Confirm updated process is healthy BEFORE trashing backup; if new build crashed on launch, auto-rollback!
        if ! is_target_alive; then
          log "ERROR: updated app failed health check after retry, rolling back to previous version"
          if [ -d "$BACKUP" ]; then
            FAILED_STAGE="${STAGED}-failed-$$"
            if [ -e "$TARGET" ]; then
              mv "$TARGET" "$FAILED_STAGE" 2>>"$LOG" || true
            fi
            if [ ! -e "$TARGET" ] && mv "$BACKUP" "$TARGET" 2>>"$LOG"; then
              /usr/bin/open -n "$TARGET" 2>>"$LOG" || true
            else
              log "ERROR: rollback skipped or failed because $TARGET still exists (prevented nested bundle corruption)"
            fi
            if [ -d "$FAILED_STAGE" ] && [ -x /usr/bin/trash ]; then
              /usr/bin/trash "$FAILED_STAGE" 2>/dev/null || true
            fi
          fi
          exit 1
        fi

        # Best-effort trash of the old bundle only AFTER new version is confirmed alive.
        if [ -d "$BACKUP" ]; then
          if [ -x /usr/bin/trash ]; then
            /usr/bin/trash "$BACKUP" 2>/dev/null || true
          fi
        fi
        log "update helper finished"
        """
    }

    private static func launchDetachedSwapAndRelaunch(stagedApp: URL, targetApp: URL, parentPID: Int32) throws {
        let scriptURL = stagedApp.deletingLastPathComponent().appendingPathComponent("apply-update.sh")
        let logPath = updaterLogURL?.path ?? stagedApp.deletingLastPathComponent().appendingPathComponent("updater.log").path
        let script = buildSwapAndRelaunchScript(
            stagedAppPath: stagedApp.path,
            targetAppPath: targetApp.path,
            parentPID: parentPID,
            logPath: logPath
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        // Detach completely via nohup + background shell so parent app exit never delivers SIGHUP to the swap helper.
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [
            "-c",
            "nohup /bin/sh \"$1\" </dev/null >>\"$2\" 2>&1 &",
            "_",
            scriptURL.path,
            logPath
        ]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
        launcher.waitUntilExit()
    }

    private static func streamDownload(
        from remoteURL: URL,
        to destination: URL,
        expectedSize: Int64,
        urlSession: URLSession = session,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        var req = URLRequest(url: remoteURL)
        req.timeoutInterval = 30
        onProgress(0.10, "正在高速下载新版安装包…")
        let (asyncBytes, resp) = try await urlSession.bytes(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw AppUpdaterError.downloadFailed("HTTP \(code)")
        }

        let fm = FileManager.default
        let partURL = destination.appendingPathExtension("part")
        if fm.fileExists(atPath: partURL.path) {
            try? fm.trashItem(at: partURL, resultingItemURL: nil)
        }
        fm.createFile(atPath: partURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partURL)
        var handleClosed = false
        defer {
            if !handleClosed {
                try? handle.close()
            }
        }

        let expectedTotal = http.expectedContentLength > 0 ? http.expectedContentLength : expectedSize
        var received: Int64 = 0
        var lastReportedBytes: Int64 = 0
        var chunkBuffer = Data()
        chunkBuffer.reserveCapacity(65_536)

        for try await byte in asyncBytes {
            try Task.checkCancellation()
            chunkBuffer.append(byte)
            if chunkBuffer.count >= 65_536 {
                try handle.write(contentsOf: chunkBuffer)
                received += Int64(chunkBuffer.count)
                chunkBuffer.removeAll(keepingCapacity: true)
                if received - lastReportedBytes >= 262_144 {
                    lastReportedBytes = received
                    let mbDone = Double(received) / 1_048_576.0
                    if expectedTotal > 0 {
                        let ratio = min(1.0, max(0.0, Double(received) / Double(expectedTotal)))
                        let mbTotal = Double(max(expectedTotal, received)) / 1_048_576.0
                        onProgress(0.10 + ratio * 0.70, String(format: "正在高速下载新版安装包 (%.1f / %.1f MB)…", mbDone, mbTotal))
                    } else {
                        onProgress(0.45, String(format: "正在高速下载新版安装包 (已收 %.1f MB)…", mbDone))
                    }
                }
            }
        }
        if !chunkBuffer.isEmpty {
            try handle.write(contentsOf: chunkBuffer)
            received += Int64(chunkBuffer.count)
            chunkBuffer.removeAll(keepingCapacity: false)
        }
        try handle.close()
        handleClosed = true

        guard received > 500_000 else {
            try? fm.trashItem(at: partURL, resultingItemURL: nil)
            throw AppUpdaterError.downloadFailed("安装包体积异常（仅 \(received) 字节）")
        }
        if fm.fileExists(atPath: destination.path) {
            try? fm.trashItem(at: destination, resultingItemURL: nil)
        }
        try fm.moveItem(at: partURL, to: destination)
        let total = expectedTotal > 0 ? max(expectedTotal, received) : received
        let mbDone = Double(received) / 1_048_576.0
        let mbTotal = Double(total) / 1_048_576.0
        onProgress(0.82, String(format: "安装包下载完成 (%.1f / %.1f MB)，准备校验…", mbDone, mbTotal))
    }

    private static func computeSHA256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 262_144)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func runProcess(_ path: String, arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        try p.run()
        // Drain both pipes concurrently BEFORE waitUntilExit() so >64KB output can never deadlock the pipe buffer.
        let group = DispatchGroup()
        nonisolated(unsafe) var outData = Data()
        nonisolated(unsafe) var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.wait()
        p.waitUntilExit()
        let outStr = String(data: outData, encoding: .utf8) ?? ""
        let errStr = String(data: errData, encoding: .utf8) ?? ""
        return (p.terminationStatus, outStr.trimmingCharacters(in: .whitespacesAndNewlines), errStr.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
