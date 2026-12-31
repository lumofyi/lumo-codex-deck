using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace CodexDeck.Services;

public enum AppAppearanceMode
{
    System,
    Light,
    Dark
}

public enum AppThemeSkin
{
    Classic,
    LumoCrimson,
    AuroraPurple,
    EmeraldMint,
    SunsetAmber,
    ObsidianGold
}

public sealed record ThemeSkinPalette(
    AppThemeSkin Skin,
    string Key,
    string Title,
    string AccentHex,
    string SecondaryHex,
    bool ForceDark
);

public sealed class SkinPackage
{
    [JsonPropertyName("id")] public string Id { get; set; } = "classic";
    [JsonPropertyName("name")] public string Name { get; set; } = "Codex 原生";
    [JsonPropertyName("subtitle")] public string Subtitle { get; set; } = "OpenAI 原生极简黑白";
    [JsonPropertyName("category")] public string Category { get; set; } = "内置精选";
    [JsonPropertyName("author")] public string Author { get; set; } = "简光官方";
    [JsonPropertyName("version")] public string Version { get; set; } = "1.0.0";
    [JsonPropertyName("appearance")] public string Appearance { get; set; } = "system";
    [JsonPropertyName("accentHex")] public string AccentHex { get; set; } = "#0A7AFF";
    [JsonPropertyName("secondaryHex")] public string SecondaryHex { get; set; } = "#3DA8FF";
    [JsonPropertyName("windowBgStartHex")] public string WindowBgStartHex { get; set; } = "#F5F7FA";
    [JsonPropertyName("windowBgMidHex")] public string WindowBgMidHex { get; set; } = "#EEF2F8";
    [JsonPropertyName("windowBgEndHex")] public string WindowBgEndHex { get; set; } = "#F7F9FC";
    [JsonPropertyName("windowBgOpacity")] public double WindowBgOpacity { get; set; }
    [JsonPropertyName("sidebarTintHex")] public string SidebarTintHex { get; set; } = "#E8EDF5";
    [JsonPropertyName("sidebarOpacity")] public double SidebarOpacity { get; set; }
    [JsonPropertyName("cardSurfaceHex")] public string CardSurfaceHex { get; set; } = "#FFFFFF";
    [JsonPropertyName("cardSurfaceOpacity")] public double CardSurfaceOpacity { get; set; }
    [JsonPropertyName("cardBorderHex")] public string CardBorderHex { get; set; } = "#0A7AFF";
    [JsonPropertyName("patternStyle")] public string PatternStyle { get; set; } = "none";
    [JsonPropertyName("badgeText")] public string? BadgeText { get; set; }
    [JsonPropertyName("downloadUrl")] public string? DownloadUrl { get; set; }

    [JsonIgnore] public bool ForceDark => string.Equals(Appearance, "dark", StringComparison.OrdinalIgnoreCase);
    [JsonIgnore] public bool ForceLight => string.Equals(Appearance, "light", StringComparison.OrdinalIgnoreCase);
    [JsonIgnore] public bool IsBuiltIn => SkinStoreService.BuiltInIds.Contains(Id);
}

public sealed class SkinCatalogPayload
{
    [JsonPropertyName("schemaVersion")] public int SchemaVersion { get; set; } = 1;
    [JsonPropertyName("updatedAt")] public string? UpdatedAt { get; set; }
    [JsonPropertyName("skins")] public List<SkinPackage> Skins { get; set; } = new();
}

public static class ThemeSkinCatalog
{
    public static readonly ThemeSkinPalette[] All =
    {
        new(AppThemeSkin.Classic, "classic", "Codex 原生", "#181818", "#5D5D5D", false),
        new(AppThemeSkin.LumoCrimson, "lumoCrimson", "简光绯红", "#B83824", "#EB6B42", false),
        new(AppThemeSkin.AuroraPurple, "auroraPurple", "赛博极光", "#7C5CFF", "#33C2FA", false),
        new(AppThemeSkin.EmeraldMint, "emeraldMint", "森系薄荷", "#10AD7A", "#29CCAD", false),
        new(AppThemeSkin.SunsetAmber, "sunsetAmber", "落日琥珀", "#EB8514", "#F0592E", false),
        new(AppThemeSkin.ObsidianGold, "obsidianGold", "极客黑金", "#E0B04D", "#F5D17A", true)
    };

    public static AppThemeSkin ParseSkin(string? raw) => (raw ?? "").ToLowerInvariant() switch
    {
        "lumocrimson" => AppThemeSkin.LumoCrimson,
        "aurorapurple" => AppThemeSkin.AuroraPurple,
        "emeraldmint" => AppThemeSkin.EmeraldMint,
        "sunsetamber" => AppThemeSkin.SunsetAmber,
        "obsidiangold" => AppThemeSkin.ObsidianGold,
        _ => AppThemeSkin.Classic
    };

    public static AppAppearanceMode ParseAppearance(string? raw) => (raw ?? "").ToLowerInvariant() switch
    {
        "light" => AppAppearanceMode.Light,
        "dark" => AppAppearanceMode.Dark,
        _ => AppAppearanceMode.System
    };

    public static ThemeSkinPalette PaletteFor(AppThemeSkin skin) =>
        All.FirstOrDefault(p => p.Skin == skin) ?? All[0];
}

public static class SkinStoreService
{
    public const string RemoteCatalogUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/catalog.json";
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(7) };

    public static string InstalledSkinsDirectory => Path.Combine(SettingsStore.DataDirectory, "skins");

    public static readonly List<SkinPackage> BuiltInSkins = new()
    {
        new() { Id = "classic", Name = "Codex 原生", Subtitle = "OpenAI 原生极简黑白", Category = "内置精选", Appearance = "system", AccentHex = "#181818", SecondaryHex = "#5D5D5D", WindowBgStartHex = "#FFFFFF", WindowBgMidHex = "#FFFFFF", WindowBgEndHex = "#F7F7F7", WindowBgOpacity = 0.0, SidebarTintHex = "#F7F7F7", SidebarOpacity = 0.0, PatternStyle = "none", BadgeText = "默认" },
        new() { Id = "lumoCrimson", Name = "简光绯红", Subtitle = "品牌朱红 · 暖玉微光", Category = "内置精选", Appearance = "system", AccentHex = "#B83824", SecondaryHex = "#EB6B42", WindowBgStartHex = "#FFF4F1", WindowBgMidHex = "#FCE8E2", WindowBgEndHex = "#FDF7F5", WindowBgOpacity = 0.52, SidebarTintHex = "#F8D8CE", SidebarOpacity = 0.22, PatternStyle = "meshGlow", BadgeText = "品牌联名" },
        new() { Id = "auroraPurple", Name = "赛博极光", Subtitle = "幻彩紫蓝 · 极光流影", Category = "内置精选", Appearance = "system", AccentHex = "#7C5CFF", SecondaryHex = "#33C2FA", WindowBgStartHex = "#F2EEFF", WindowBgMidHex = "#EAE8FF", WindowBgEndHex = "#ECF8FF", WindowBgOpacity = 0.55, SidebarTintHex = "#DFD7FF", SidebarOpacity = 0.24, PatternStyle = "auroraWave", BadgeText = "极光流影" },
        new() { Id = "emeraldMint", Name = "森系薄荷", Subtitle = "翡翠护眼绿 · 清新柔光", Category = "内置精选", Appearance = "system", AccentHex = "#10AD7A", SecondaryHex = "#29CCAD", WindowBgStartHex = "#EDFBF5", WindowBgMidHex = "#E3F7EF", WindowBgEndHex = "#F2FCF9", WindowBgOpacity = 0.55, SidebarTintHex = "#CEEFE2", SidebarOpacity = 0.22, PatternStyle = "meshGlow", BadgeText = "清新护眼" },
        new() { Id = "sunsetAmber", Name = "落日琥珀", Subtitle = "暖调金橘 · 黄昏霞光", Category = "内置精选", Appearance = "system", AccentHex = "#EB8514", SecondaryHex = "#F0592E", WindowBgStartHex = "#FFF7EC", WindowBgMidHex = "#FDEBD6", WindowBgEndHex = "#FFF9F0", WindowBgOpacity = 0.55, SidebarTintHex = "#F9DFC0", SidebarOpacity = 0.24, PatternStyle = "meshGlow", BadgeText = "暖调氛围" },
        new() { Id = "obsidianGold", Name = "极客黑金", Subtitle = "深邃黑曜石 · 香槟流金", Category = "内置精选", Appearance = "dark", AccentHex = "#E0B04D", SecondaryHex = "#F5D17A", WindowBgStartHex = "#0D0D11", WindowBgMidHex = "#16130E", WindowBgEndHex = "#0E0D10", WindowBgOpacity = 0.85, SidebarTintHex = "#15120D", SidebarOpacity = 0.45, PatternStyle = "meshGlow", BadgeText = "黑金旗舰" }
    };

    public static readonly HashSet<string> BuiltInIds = new(BuiltInSkins.Select(s => s.Id), StringComparer.OrdinalIgnoreCase);

    public static readonly List<SkinPackage> BundledStoreCatalog = new()
    {
        new() { Id = "sakura-breeze", Name = "樱花物语", Subtitle = "日系浅粉樱吹雪 · 柔光通透", Category = "治愈浅色", Appearance = "light", AccentHex = "#E85D88", SecondaryHex = "#FF9BB8", WindowBgStartHex = "#FFF1F5", WindowBgMidHex = "#FFE4EE", WindowBgEndHex = "#FDF7FA", WindowBgOpacity = 0.78, SidebarTintHex = "#FFD9E8", SidebarOpacity = 0.30, PatternStyle = "sakuraGlow", BadgeText = "人气爆款", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/sakura-breeze.lumoskin.json" },
        new() { Id = "cyberpunk-neon", Name = "霓虹夜城 2077", Subtitle = "赛博洋红 × 荧光青 · 科技网格", Category = "极客暗黑", Appearance = "dark", AccentHex = "#FF2E93", SecondaryHex = "#00E5FF", WindowBgStartHex = "#0B0818", WindowBgMidHex = "#160B2B", WindowBgEndHex = "#081422", WindowBgOpacity = 0.88, SidebarTintHex = "#1A0D33", SidebarOpacity = 0.50, PatternStyle = "cyberGrid", BadgeText = "赛博炫酷", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/cyberpunk-neon.lumoskin.json" },
        new() { Id = "deep-ocean", Name = "深海幽蓝", Subtitle = "午夜深蓝极光 · 沉浸专注护眼", Category = "极客暗黑", Appearance = "dark", AccentHex = "#38BDF8", SecondaryHex = "#2DD4BF", WindowBgStartHex = "#061322", WindowBgMidHex = "#0B2038", WindowBgEndHex = "#071726", WindowBgOpacity = 0.86, SidebarTintHex = "#0A1E36", SidebarOpacity = 0.48, PatternStyle = "auroraWave", BadgeText = "夜间护眼", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/deep-ocean.lumoskin.json" },
        new() { Id = "matcha-latte", Name = "京都抹茶", Subtitle = "低饱和奶油抹茶 · 清爽护眼浅色", Category = "治愈浅色", Appearance = "light", AccentHex = "#4D8B55", SecondaryHex = "#88B872", WindowBgStartHex = "#F4F8F0", WindowBgMidHex = "#E8F2E2", WindowBgEndHex = "#F8FAF4", WindowBgOpacity = 0.80, SidebarTintHex = "#D9EBD1", SidebarOpacity = 0.32, PatternStyle = "meshGlow", BadgeText = "护眼推荐", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/matcha-latte.lumoskin.json" },
        new() { Id = "ink-bamboo", Name = "水墨江南", Subtitle = "宣纸青黛留白 · 东方雅致韵味", Category = "国风雅韵", Appearance = "light", AccentHex = "#2C6B74", SecondaryHex = "#5E9494", WindowBgStartHex = "#F4F3EE", WindowBgMidHex = "#E9ECE8", WindowBgEndHex = "#F5F4F0", WindowBgOpacity = 0.82, SidebarTintHex = "#DCE3DF", SidebarOpacity = 0.34, PatternStyle = "inkWash", BadgeText = "国风限定", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/ink-bamboo.lumoskin.json" },
        new() { Id = "nebula-violet", Name = "星际紫雾", Subtitle = "深空星云流光 · 梦幻紫罗兰", Category = "极客暗黑", Appearance = "dark", AccentHex = "#A855F7", SecondaryHex = "#EC4899", WindowBgStartHex = "#120A24", WindowBgMidHex = "#21113B", WindowBgEndHex = "#140D26", WindowBgOpacity = 0.86, SidebarTintHex = "#1F1238", SidebarOpacity = 0.48, PatternStyle = "auroraWave", BadgeText = "流光质感", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/nebula-violet.lumoskin.json" },
        new() { Id = "matrix-terminal", Name = "黑客终端", Subtitle = "翡翠代码绿 × 纯黑点阵矩阵", Category = "极客暗黑", Appearance = "dark", AccentHex = "#22C55E", SecondaryHex = "#10B981", WindowBgStartHex = "#050D08", WindowBgMidHex = "#0A1B11", WindowBgEndHex = "#06100A", WindowBgOpacity = 0.90, SidebarTintHex = "#091A10", SidebarOpacity = 0.52, PatternStyle = "dotMatrix", BadgeText = "极客必装", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/matrix-terminal.lumoskin.json" },
        new() { Id = "warm-latte", Name = "奶油拿铁", Subtitle = "焦糖燕麦暖调 · 午后咖啡馆质感", Category = "治愈浅色", Appearance = "light", AccentHex = "#B46934", SecondaryHex = "#DCA06B", WindowBgStartHex = "#FBF5EE", WindowBgMidHex = "#F5E9DB", WindowBgEndHex = "#FAF6F0", WindowBgOpacity = 0.80, SidebarTintHex = "#EDE0CF", SidebarOpacity = 0.34, PatternStyle = "meshGlow", BadgeText = "温暖舒适", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/warm-latte.lumoskin.json" }
    };

    public static string SanitizeId(string raw)
    {
        var sb = new StringBuilder();
        foreach (var ch in raw ?? "")
        {
            if (char.IsLetterOrDigit(ch) || ch is '-' or '_') sb.Append(ch);
        }
        return sb.Length == 0 ? "custom-skin" : sb.ToString();
    }

    public static List<SkinPackage> LoadInstalledCustomSkins(string? directory = null)
    {
        var dir = directory ?? InstalledSkinsDirectory;
        var list = new List<SkinPackage>();
        if (!Directory.Exists(dir)) return list;
        foreach (var file in Directory.EnumerateFiles(dir, "*.lumoskin.json"))
        {
            try
            {
                var pack = JsonSerializer.Deserialize<SkinPackage>(File.ReadAllText(file));
                if (pack is not null && !string.IsNullOrWhiteSpace(pack.Id) && !BuiltInIds.Contains(pack.Id))
                    list.Add(pack);
            }
            catch { }
        }
        return list.OrderBy(s => s.Name, StringComparer.Ordinal).ToList();
    }

    public static SkinPackage ResolveActiveSkin(string? skinId, string? directory = null)
    {
        var all = BuiltInSkins.Concat(LoadInstalledCustomSkins(directory));
        return all.FirstOrDefault(s => string.Equals(s.Id, skinId, StringComparison.OrdinalIgnoreCase)) ?? BuiltInSkins[0];
    }

    public static void SaveInstalledSkin(SkinPackage pack, string? directory = null)
    {
        var dir = directory ?? InstalledSkinsDirectory;
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, $"{SanitizeId(pack.Id)}.lumoskin.json");
        var json = JsonSerializer.Serialize(pack, new JsonSerializerOptions { WriteIndented = true });
        File.WriteAllText(path, json, new UTF8Encoding(false));
    }

    public static void UninstallSkin(string id, string? directory = null)
    {
        if (BuiltInIds.Contains(id)) return;
        var dir = directory ?? InstalledSkinsDirectory;
        var path = Path.Combine(dir, $"{SanitizeId(id)}.lumoskin.json");
        try { if (File.Exists(path)) File.Delete(path); } catch { }
    }

    public static async Task<(SkinPackage Skin, bool FromCloud)> DownloadAndInstallSkinAsync(SkinPackage item, string? directory = null)
    {
        if (!string.IsNullOrWhiteSpace(item.DownloadUrl)
            && Uri.TryCreate(item.DownloadUrl, UriKind.Absolute, out var uri)
            && uri.Scheme == Uri.UriSchemeHttps)
        {
            try
            {
                var json = await Http.GetStringAsync(uri);
                var parsed = JsonSerializer.Deserialize<SkinPackage>(json);
                if (parsed is not null && !string.IsNullOrWhiteSpace(parsed.Id))
                {
                    SaveInstalledSkin(parsed, directory);
                    return (parsed, true);
                }
            }
            catch { }
        }
        SaveInstalledSkin(item, directory);
        return (item, false);
    }

    public static async Task<(List<SkinPackage> Skins, bool FromCloud)> FetchMergedCatalogAsync()
    {
        try
        {
            var json = await Http.GetStringAsync(RemoteCatalogUrl);
            var payload = JsonSerializer.Deserialize<SkinCatalogPayload>(json);
            if (payload?.Skins is { Count: > 0 })
            {
                var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                var merged = new List<SkinPackage>();
                foreach (var s in payload.Skins.Concat(BundledStoreCatalog))
                {
                    if (!string.IsNullOrWhiteSpace(s.Id) && seen.Add(s.Id)) merged.Add(s);
                }
                return (merged, true);
            }
        }
        catch { }
        return (BundledStoreCatalog.ToList(), false);
    }
}
