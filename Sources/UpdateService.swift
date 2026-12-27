import Foundation
import CryptoKit
import AppKit

/// 跨平台统一更新清单 `latest.json` 模型，兼容 GitHub Releases 与自建 HTTPS 服务器。
struct UpdateManifest: Decodable {
    struct PlatformAsset: Decodable {
        let url: String
        let sha256: String
    }

    let version: String
    let releaseNotes: String?
    let publishedAt: String?
    let platforms: [String: PlatformAsset]
}

enum UpdateCheckResult {
    case upToDate(current: String)
    case available(current: String, manifest: UpdateManifest, asset: UpdateManifest.PlatformAsset)
    case notConfigured
}

enum UpdateServiceError: LocalizedError {
    case invalidFeedURL
    case network(String)
    case badResponse(String)
    case sha256Mismatch(expected: String, actual: String)
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidFeedURL: return "更新源地址无效"
        case .network(let msg): return msg
        case .badResponse(let msg): return msg
        case .sha256Mismatch: return "更新包校验失败（SHA-256 不匹配），已取消安装"
        case .installFailed(let msg): return "安装更新失败：\(msg)"
        }
    }
}

/// 语义化版本简单比较（如 1.2.0 > 1.1.9）。
struct SemVer: Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "^v", with: "", options: .regularExpression)
        let core = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? trimmed
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

struct PendingUpdateInfo: Codable {
    let version: String
    let zipPath: String
    let sha256: String
    let releaseNotes: String?
    let downloadedAt: TimeInterval
}

final class UpdateService {
    static let feedURLDefaultsKey = "updateFeedURL"
    static let defaultInfoPlistKey = "CodexDeckUpdateFeedURL"

    static var pendingDirURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LumoCodexDeck/PendingUpdate", isDirectory: true)
    }

    static var pendingMetaURL: URL {
        pendingDirURL.appendingPathComponent("pending.json")
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    static var platformKey: String {
        #if arch(arm64)
        return "darwin-arm64"
        #else
        return "darwin-x64"
        #endif
    }

    static func resolvedFeedURLString() -> String? {
        if let env = ProcessInfo.processInfo.environment["CODEXDECK_UPDATE_URL"], !env.isEmpty {
            return env
        }
        if let custom = UserDefaults.standard.string(forKey: feedURLDefaultsKey), !custom.isEmpty {
            return custom
        }
        if let plistURL = Bundle.main.infoDictionary?[defaultInfoPlistKey] as? String, !plistURL.isEmpty {
            return plistURL
        }
        return nil
    }

    private final class DownloadBox: @unchecked Sendable {
        var data: Data?
        var error: Error?
        var statusCode: Int = 0
    }

    static func checkForUpdates() throws -> UpdateCheckResult {
        guard let rawURL = resolvedFeedURLString(),
              !rawURL.contains("<owner>"),
              let url = URL(string: rawURL),
              isAllowedUpdateURL(url) else {
            return .notConfigured
        }

        let data = try fetchData(from: url)
        let manifest: UpdateManifest
        do {
            manifest = try JSONDecoder().decode(UpdateManifest.self, from: data)
        } catch {
            throw UpdateServiceError.badResponse("更新清单格式无效：\(error.localizedDescription)")
        }

        guard let asset = manifest.platforms[platformKey] ?? manifest.platforms["darwin-universal"] else {
            return .upToDate(current: currentVersion)
        }

        guard let current = SemVer(currentVersion), let remote = SemVer(manifest.version) else {
            return manifest.version != currentVersion
                ? .available(current: currentVersion, manifest: manifest, asset: asset)
                : .upToDate(current: currentVersion)
        }

        return remote > current
            ? .available(current: currentVersion, manifest: manifest, asset: asset)
            : .upToDate(current: currentVersion)
    }

    /// 后台静默下载更新包并严格校验 SHA-256，完成后保存 pending.json 供立即重启更新或下次启动自动应用。
    static func stageUpdate(version: String, asset: UpdateManifest.PlatformAsset, releaseNotes: String? = nil) throws -> PendingUpdateInfo {
        guard let url = URL(string: asset.url), isAllowedUpdateURL(url) else {
            throw UpdateServiceError.invalidFeedURL
        }

        // 若本地已缓存同一版本且校验通过，直接复用，避免重复下载。
        if let existing = loadPendingUpdate(),
           existing.version == version,
           FileManager.default.fileExists(atPath: existing.zipPath) {
            return existing
        }

        let archiveData = try fetchData(from: url, timeout: 120)
        let actualSHA = sha256Hex(archiveData)
        let expectedSHA = asset.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !expectedSHA.isEmpty && actualSHA != expectedSHA {
            throw UpdateServiceError.sha256Mismatch(expected: expectedSHA, actual: actualSHA)
        }

        let fm = FileManager.default
        try? fm.removeItem(at: pendingDirURL)
        try fm.createDirectory(at: pendingDirURL, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])

        let zipURL = pendingDirURL.appendingPathComponent("update-\(version).zip")
        try archiveData.write(to: zipURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: zipURL.path)

        let info = PendingUpdateInfo(
            version: version,
            zipPath: zipURL.path,
            sha256: actualSHA,
            releaseNotes: releaseNotes,
            downloadedAt: Date().timeIntervalSince1970
        )
        let metaData = try JSONEncoder().encode(info)
        try metaData.write(to: pendingMetaURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pendingMetaURL.path)
        return info
    }

    static func loadPendingUpdate() -> PendingUpdateInfo? {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: pendingMetaURL),
              let info = try? JSONDecoder().decode(PendingUpdateInfo.self, from: data) else {
            return nil
        }
        guard let current = SemVer(currentVersion),
              let pending = SemVer(info.version),
              pending > current else {
            clearPendingUpdate()
            return nil
        }
        guard fm.fileExists(atPath: info.zipPath),
              let zipData = try? Data(contentsOf: URL(fileURLWithPath: info.zipPath)),
              sha256Hex(zipData) == info.sha256.lowercased() else {
            clearPendingUpdate()
            return nil
        }
        return info
    }

    static func clearPendingUpdate() {
        try? FileManager.default.removeItem(at: pendingDirURL)
    }

    /// 应用已经预下载并校验通过的更新包：在当前进程退出后原子替换旧 .app 并自动重启。
    static func applyPendingUpdate(_ info: PendingUpdateInfo, terminateApp: Bool = true) throws {
        let fm = FileManager.default
        let currentAppURL = Bundle.main.bundleURL
        guard currentAppURL.pathExtension == "app" else {
            throw UpdateServiceError.installFailed("当前未以 .app 包方式运行")
        }
        let zipURL = URL(fileURLWithPath: info.zipPath)
        guard fm.fileExists(atPath: zipURL.path) else {
            clearPendingUpdate()
            throw UpdateServiceError.installFailed("预下载更新包已丢失")
        }

        let stagingDir = fm.temporaryDirectory.appendingPathComponent("codexdeck-apply-\(UUID().uuidString)")
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let extractDir = stagingDir.appendingPathComponent("extracted")
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-xk", zipURL.path, extractDir.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            try? fm.removeItem(at: stagingDir)
            throw UpdateServiceError.installFailed("解压更新包失败")
        }

        let contents = try fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
        guard let newAppURL = contents.first(where: { $0.pathExtension == "app" }) else {
            try? fm.removeItem(at: stagingDir)
            throw UpdateServiceError.installFailed("更新包中未找到 .app 应用")
        }

        // 先清除 pending 缓存，防止重启后循环触发更新。
        clearPendingUpdate()

        let scriptURL = stagingDir.appendingPathComponent("apply_update.sh")
        let pid = ProcessInfo.processInfo.processIdentifier
        let escCurrent = "'" + currentAppURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let escNew = "'" + newAppURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let escStaging = "'" + stagingDir.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = """
        #!/bin/sh
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        BACKUP=\(escCurrent)".bak.$$"
        if mv \(escCurrent) "$BACKUP" 2>/dev/null; then
          if /usr/bin/ditto \(escNew) \(escCurrent); then
            rm -rf "$BACKUP"
          else
            rm -rf \(escCurrent)
            mv "$BACKUP" \(escCurrent)
          fi
        else
          rm -rf \(escCurrent)
          /usr/bin/ditto \(escNew) \(escCurrent)
        fi
        xattr -cr \(escCurrent) 2>/dev/null || true
        open \(escCurrent)
        rm -rf \(escStaging)
        """
        try Data(script.utf8).write(to: scriptURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let runner = Process()
        runner.executableURL = URL(fileURLWithPath: "/bin/sh")
        runner.arguments = [scriptURL.path]
        try runner.run()

        if terminateApp {
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    /// 供 App 启动极早期调用：若上次已静默下载好新版本，直接自动完成更新并重启。
    static func applyPendingUpdateOnLaunchIfNeeded() -> Bool {
        guard let info = loadPendingUpdate() else { return false }
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        do {
            try applyPendingUpdate(info, terminateApp: true)
            return true
        } catch {
            clearPendingUpdate()
            return false
        }
    }

    static func downloadAndInstall(asset: UpdateManifest.PlatformAsset) throws {
        guard let url = URL(string: asset.url), isAllowedUpdateURL(url) else {
            throw UpdateServiceError.invalidFeedURL
        }
        let info = try stageUpdate(version: "999.0.0", asset: asset)
        try applyPendingUpdate(info, terminateApp: true)
    }

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 线上强制 HTTPS；仅在本地联调时允许 loopback 地址（127.0.0.1 / localhost）。
    static func isAllowedUpdateURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" { return true }
        if scheme == "http", let host = url.host?.lowercased(),
           host == "127.0.0.1" || host == "localhost" {
            return true
        }
        return false
    }

    private static func fetchData(from url: URL, timeout: TimeInterval = 20) throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("CodexDeck/\(currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")

        let semaphore = DispatchSemaphore(value: 0)
        let box = DownloadBox()
        let task = session.dataTask(with: request) { data, response, error in
            box.data = data
            box.error = error
            box.statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            semaphore.signal()
        }
        task.resume()

        if semaphore.wait(timeout: .now() + timeout + 5) == .timedOut {
            task.cancel()
            throw UpdateServiceError.network("请求超时：\(url.host ?? "network")")
        }
        if let err = box.error {
            throw UpdateServiceError.network(err.localizedDescription)
        }
        guard (200..<300).contains(box.statusCode) else {
            throw UpdateServiceError.badResponse("HTTP \(box.statusCode)：\(url.host ?? "network")")
        }
        guard let data = box.data, !data.isEmpty else {
            throw UpdateServiceError.badResponse("服务器返回空内容")
        }
        return data
    }
}
