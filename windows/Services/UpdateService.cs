using System.Diagnostics;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace CodexDeck.Services;

public sealed class UpdateManifest
{
    public sealed class PlatformAsset
    {
        [JsonPropertyName("url")] public string Url { get; set; } = "";
        [JsonPropertyName("sha256")] public string Sha256 { get; set; } = "";
    }

    [JsonPropertyName("version")] public string Version { get; set; } = "";
    [JsonPropertyName("releaseNotes")] public string? ReleaseNotes { get; set; }
    [JsonPropertyName("platforms")] public Dictionary<string, PlatformAsset> Platforms { get; set; } = new();
}

public sealed class PendingUpdateInfo
{
    public string Version { get; set; } = "";
    public string ZipPath { get; set; } = "";
    public string Sha256 { get; set; } = "";
    public string? ReleaseNotes { get; set; }
    public long DownloadedAtUnix { get; set; }
}

public static class UpdateService
{
    private static readonly HttpClient Http = CreateClient();

    private static HttpClient CreateClient()
    {
        var c = new HttpClient { Timeout = TimeSpan.FromSeconds(120) };
        c.DefaultRequestHeaders.UserAgent.ParseAdd($"LumoCodexDeck/{CurrentVersion} (Windows)");
        return c;
    }

    public static string CurrentVersion
    {
        get
        {
            var v = typeof(UpdateService).Assembly.GetName().Version;
            return v is null ? "1.0.0" : $"{v.Major}.{v.Minor}.{v.Build}";
        }
    }

    public static string PendingDir => Path.Combine(SettingsStore.DataDirectory, "PendingUpdate");
    public static string PendingMetaPath => Path.Combine(PendingDir, "pending.json");

    public static bool IsAllowedUpdateUrl(string? rawUrl)
    {
        if (!Uri.TryCreate(rawUrl, UriKind.Absolute, out var uri)) return false;
        if (string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) return true;
        if (string.Equals(uri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase) && uri.IsLoopback)
            return true;
        return false;
    }

    public static bool IsNewerVersion(string remoteRaw, string currentRaw)
    {
        var r = remoteRaw.Trim().TrimStart('v', 'V').Split('-')[0];
        var c = currentRaw.Trim().TrimStart('v', 'V').Split('-')[0];
        if (Version.TryParse(r, out var rv) && Version.TryParse(c, out var cv))
            return rv > cv;
        return !string.Equals(r, c, StringComparison.OrdinalIgnoreCase);
    }

    public static string? ResolveFeedUrl()
    {
        var env = Environment.GetEnvironmentVariable("CODEXDECK_UPDATE_URL");
        if (!string.IsNullOrWhiteSpace(env)) return env;

        var configPath = Path.Combine(AppContext.BaseDirectory, "appsettings.json");
        if (!File.Exists(configPath)) return null;
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllText(configPath));
            return doc.RootElement.TryGetProperty("UpdateFeedUrl", out var url) ? url.GetString() : null;
        }
        catch
        {
            return null;
        }
    }

    public static async Task<(bool Available, UpdateManifest? Manifest, UpdateManifest.PlatformAsset? Asset, bool Configured)> CheckAsync(CancellationToken ct = default)
    {
        var feedUrl = ResolveFeedUrl();
        if (string.IsNullOrWhiteSpace(feedUrl) || feedUrl.Contains("<owner>", StringComparison.Ordinal) || !IsAllowedUpdateUrl(feedUrl))
            return (false, null, null, false);

        var manifest = await Http.GetFromJsonAsync<UpdateManifest>(feedUrl, ct);
        if (manifest is null) return (false, null, null, true);

        var key = System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture == System.Runtime.InteropServices.Architecture.Arm64
            ? "win-arm64"
            : "win-x64";
        if (!manifest.Platforms.TryGetValue(key, out var asset) && !manifest.Platforms.TryGetValue("win-x64", out asset))
            return (false, manifest, null, true);

        return (IsNewerVersion(manifest.Version, CurrentVersion), manifest, asset, true);
    }

    /// <summary>后台静默预下载并严格校验 SHA-256，供立即更新或下次启动自动升级。</summary>
    public static async Task<PendingUpdateInfo> StageUpdateAsync(
        string version,
        UpdateManifest.PlatformAsset asset,
        string? releaseNotes = null,
        string? pendingDirOverride = null,
        CancellationToken ct = default)
    {
        if (!IsAllowedUpdateUrl(asset.Url))
            throw new InvalidOperationException("更新包下载地址不安全（仅允许 HTTPS）。");

        var existing = LoadPendingUpdate(pendingDirOverride);
        if (existing is not null && string.Equals(existing.Version, version, StringComparison.OrdinalIgnoreCase))
            return existing;

        var bytes = await Http.GetByteArrayAsync(asset.Url, ct);
        var actualHash = ComputeSha256Hex(bytes);
        var expectedHash = (asset.Sha256 ?? "").Trim().ToLowerInvariant();
        if (!string.IsNullOrEmpty(expectedHash) && actualHash != expectedHash)
            throw new InvalidOperationException("更新包 SHA-256 校验失败，已中止安装。");

        var dir = pendingDirOverride ?? PendingDir;
        if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true);
        Directory.CreateDirectory(dir);

        var zipPath = Path.Combine(dir, $"update-{version}.zip");
        await File.WriteAllBytesAsync(zipPath, bytes, ct);

        var info = new PendingUpdateInfo
        {
            Version = version,
            ZipPath = zipPath,
            Sha256 = actualHash,
            ReleaseNotes = releaseNotes,
            DownloadedAtUnix = DateTimeOffset.UtcNow.ToUnixTimeSeconds()
        };
        await File.WriteAllTextAsync(Path.Combine(dir, "pending.json"), JsonSerializer.Serialize(info), ct);
        return info;
    }

    public static PendingUpdateInfo? LoadPendingUpdate(string? pendingDirOverride = null, string? currentVersionOverride = null)
    {
        var dir = pendingDirOverride ?? PendingDir;
        var metaPath = Path.Combine(dir, "pending.json");
        if (!File.Exists(metaPath)) return null;
        try
        {
            var info = JsonSerializer.Deserialize<PendingUpdateInfo>(File.ReadAllText(metaPath));
            if (info is null || !IsNewerVersion(info.Version, currentVersionOverride ?? CurrentVersion))
            {
                ClearPendingUpdate(dir);
                return null;
            }
            if (!File.Exists(info.ZipPath))
            {
                ClearPendingUpdate(dir);
                return null;
            }
            var actualHash = ComputeSha256Hex(File.ReadAllBytes(info.ZipPath));
            if (!string.Equals(actualHash, info.Sha256, StringComparison.OrdinalIgnoreCase))
            {
                ClearPendingUpdate(dir);
                return null;
            }
            return info;
        }
        catch
        {
            ClearPendingUpdate(dir);
            return null;
        }
    }

    public static void ClearPendingUpdate(string? pendingDirOverride = null)
    {
        var dir = pendingDirOverride ?? PendingDir;
        try { if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true); }
        catch { }
    }

    /// <summary>退出当前进程后通过独立 PowerShell 脚本解压覆盖安装目录并重新启动。</summary>
    public static void ApplyPendingUpdate(PendingUpdateInfo info)
    {
        if (!File.Exists(info.ZipPath))
        {
            ClearPendingUpdate();
            throw new InvalidOperationException("预下载更新包已丢失");
        }

        var installDir = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar);
        var exePath = Environment.ProcessPath ?? Path.Combine(installDir, "CodexDeck.exe");
        var stageDir = Path.Combine(Path.GetTempPath(), $"lumo-codexdeck-apply-{Guid.NewGuid():N}");
        Directory.CreateDirectory(stageDir);
        var copiedZip = Path.Combine(stageDir, "update.zip");
        File.Copy(info.ZipPath, copiedZip, overwrite: true);

        // 先清 pending，防止下次启动死循环
        ClearPendingUpdate();

        var pid = Environment.ProcessId;
        var scriptPath = Path.Combine(stageDir, "apply_update.ps1");
        static string Esc(string s) => s.Replace("'", "''");
        var script = $@"
$ErrorActionPreference = 'Stop'
while (Get-Process -Id {pid} -ErrorAction SilentlyContinue) {{ Start-Sleep -Milliseconds 200 }}
$extractDir = '{Esc(Path.Combine(stageDir, "extracted"))}'
Expand-Archive -Path '{Esc(copiedZip)}' -DestinationPath $extractDir -Force
Copy-Item -Path (Join-Path $extractDir '*') -Destination '{Esc(installDir)}' -Recurse -Force
Start-Process -FilePath '{Esc(exePath)}'
Remove-Item -Path '{Esc(stageDir)}' -Recurse -Force -ErrorAction SilentlyContinue
";
        File.WriteAllText(scriptPath, script);

        Process.Start(new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = $"-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"{scriptPath}\"",
            UseShellExecute = false,
            CreateNoWindow = true
        });
    }

    public static bool ApplyPendingUpdateOnLaunchIfNeeded()
    {
        var info = LoadPendingUpdate();
        if (info is null) return false;
        try
        {
            ApplyPendingUpdate(info);
            return true;
        }
        catch
        {
            ClearPendingUpdate();
            return false;
        }
    }

    public static string ComputeSha256Hex(byte[] data) =>
        Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();
}
