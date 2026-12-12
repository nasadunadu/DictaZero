import Foundation
import CryptoKit
import AppKit

public struct MacOSReleaseAsset: Codable, Equatable, Sendable {
    public let dmgUrl: String
    public let fallbackDmgUrl: String?
    public let fileName: String?
    public let sizeBytes: Int64?
    public let sha256: String?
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
    public static let compiledVersion = "0.7.4"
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

    public static func fetchLatestManifest(forceRefresh: Bool = false) async throws -> AppVersionManifest {
        let urlStr = forceRefresh ? "\(versionEndpoint)?refresh=1" : versionEndpoint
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
        let candidateURLs = [macAsset.dmgUrl, macAsset.fallbackDmgUrl ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !candidateURLs.isEmpty else {
            throw AppUpdaterError.invalidURL
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TypeZero-Update-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let fileName = macAsset.fileName ?? "DictaZero-\(manifest.tag)-macOS-arm64.dmg"
        let dmgURL = workDir.appendingPathComponent(fileName)

        onProgress(0.04, "正在连接高速下载节点…")
        var lastDownloadErr: Error = AppUpdaterError.downloadFailed("无可用下载节点")
        var downloaded = false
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
                downloaded = true
                break
            } catch {
                lastDownloadErr = error
                if idx + 1 < candidateURLs.count {
                    onProgress(0.06, "主节点较慢，自动切换备用高速线路…")
                }
            }
        }
        guard downloaded else {
            throw lastDownloadErr
        }

        // Mandatory SHA-256 integrity verification (fail-closed: never strip quarantine on unverified DMG)
        onProgress(0.84, "正在校验 Apple 公证安装包完整性 (SHA-256)…")
        let actualSha = try computeSHA256(fileURL: dmgURL)
        if actualSha != expectedSha {
            throw AppUpdaterError.checksumMismatch(expected: expectedSha, actual: actualSha)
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

        onProgress(0.94, "正在准备新版本 \(L10n.t("brand.name")) \(manifest.tag)…")
        let stagedApp = workDir.appendingPathComponent("TypeZero.app", isDirectory: true)
        let dittoRes = try runProcess("/usr/bin/ditto", arguments: [mountedApp.path, stagedApp.path])
        guard dittoRes.status == 0 else {
            throw AppUpdaterError.installFailed("解包失败（ditto exit \(dittoRes.status)）")
        }

        // Detach DMG BEFORE spawning swap script so hdiutil never delays app termination or relaunch.
        _ = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-quiet", "-force"])
        isMounted = false

        onProgress(0.98, "正在切换至 \(manifest.tag) 并自动重启…")
        try launchDetachedSwapAndRelaunch(stagedApp: stagedApp, targetApp: targetAppURL, parentPID: ProcessInfo.processInfo.processIdentifier)
        return true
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

        sleep 1.5
        if ! /usr/bin/pgrep -f "$TARGET/Contents/MacOS/TypeZero" >/dev/null 2>&1; then
          log "first launch check missed running process, retrying open"
          /usr/bin/open "$TARGET" 2>>"$LOG" || true
        fi

        # Best-effort trash of the old bundle; failure here must NEVER abort or undo the update.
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
        let (tempURL, resp) = try await urlSession.download(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw AppUpdaterError.downloadFailed("HTTP \(code)")
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try? fm.removeItem(at: destination)
        }
        try fm.moveItem(at: tempURL, to: destination)
        let attrs = try fm.attributesOfItem(atPath: destination.path)
        let received = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard received > 500_000 else {
            throw AppUpdaterError.downloadFailed("安装包体积异常（仅 \(received) 字节）")
        }
        let total = http.expectedContentLength > 0 ? http.expectedContentLength : max(expectedSize, received)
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
