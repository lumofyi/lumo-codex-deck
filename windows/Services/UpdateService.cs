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

public static class UpdateService
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(20) };

    public static string CurrentVersion => typeof(UpdateService).Assembly.GetName().Version!.ToString(3);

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

    public static bool IsAllowedUpdateUrl(string? rawUrl)
    {
        if (!Uri.TryCreate(rawUrl, UriKind.Absolute, out var uri)) return false;
        if (string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) return true;
        if (string.Equals(uri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase)
            && uri.IsLoopback)
            return true;
        return false;
    }

    public static async Task<(bool Available, UpdateManifest? Manifest, UpdateManifest.PlatformAsset? Asset, bool Configured)> CheckAsync(CancellationToken ct = default)
    {
        var feedUrl = ResolveFeedUrl();
        if (string.IsNullOrWhiteSpace(feedUrl) || feedUrl.Contains("<owner>", StringComparison.Ordinal) || !IsAllowedUpdateUrl(feedUrl))
            return (false, null, null, false);

        var manifest = await Http.GetFromJsonAsync<UpdateManifest>(feedUrl, ct);
        if (manifest is null) return (false, null, null, true);

        var key = OperatingSystem.IsWindows() && System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture == System.Runtime.InteropServices.Architecture.Arm64
            ? "win-arm64"
            : "win-x64";
        if (!manifest.Platforms.TryGetValue(key, out var asset))
            return (false, manifest, null, true);

        var isNewer = Version.TryParse(manifest.Version.TrimStart('v'), out var remote)
                      && Version.TryParse(CurrentVersion, out var local)
                      && remote > local;
        return (isNewer, manifest, asset, true);
    }

    public static async Task<string> DownloadAndVerifyAsync(UpdateManifest.PlatformAsset asset, CancellationToken ct = default)
    {
        if (!IsAllowedUpdateUrl(asset.Url))
            throw new InvalidOperationException("更新包下载地址不安全（仅允许 HTTPS）。");
        var bytes = await Http.GetByteArrayAsync(asset.Url, ct);
        var actualHash = Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
        if (!string.IsNullOrWhiteSpace(asset.Sha256) && actualHash != asset.Sha256.Trim().ToLowerInvariant())
            throw new InvalidOperationException("更新包 SHA-256 校验失败，已中止安装。");

        var target = Path.Combine(Path.GetTempPath(), $"CodexDeck-update-{Guid.NewGuid():N}.zip");
        await File.WriteAllBytesAsync(target, bytes, ct);
        return target;
    }
}
