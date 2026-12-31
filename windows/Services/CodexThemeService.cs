using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace CodexDeck.Services;

public sealed class CodexThemePack
{
    [JsonPropertyName("id")] public string Id { get; set; } = "codex-default-dark";
    [JsonPropertyName("name")] public string Name { get; set; } = "Codex 官方暗黑";
    [JsonPropertyName("subtitle")] public string Subtitle { get; set; } = "";
    [JsonPropertyName("category")] public string Category { get; set; } = "内置经典";
    [JsonPropertyName("author")] public string Author { get; set; } = "简光官方";
    [JsonPropertyName("version")] public string Version { get; set; } = "1.0.0";
    [JsonPropertyName("variant")] public string Variant { get; set; } = "dark";
    [JsonPropertyName("codeThemeId")] public string CodeThemeId { get; set; } = "codex";
    [JsonPropertyName("accent")] public string Accent { get; set; } = "#339CFF";
    [JsonPropertyName("surface")] public string Surface { get; set; } = "#181818";
    [JsonPropertyName("ink")] public string Ink { get; set; } = "#FFFFFF";
    [JsonPropertyName("contrast")] public int Contrast { get; set; } = 60;
    [JsonPropertyName("opaqueWindows")] public bool OpaqueWindows { get; set; } = true;
    [JsonPropertyName("diffAdded")] public string DiffAdded { get; set; } = "#40C977";
    [JsonPropertyName("diffRemoved")] public string DiffRemoved { get; set; } = "#FA423E";
    [JsonPropertyName("skill")] public string Skill { get; set; } = "#AD7BF9";
    [JsonPropertyName("badgeText")] public string? BadgeText { get; set; }
    [JsonPropertyName("downloadUrl")] public string? DownloadUrl { get; set; }

    [JsonIgnore] public bool IsDark => string.Equals(Variant, "dark", StringComparison.OrdinalIgnoreCase);
    [JsonIgnore] public bool IsBuiltIn => CodexThemeService.BuiltInIds.Contains(Id);

    [JsonIgnore]
    public string CodexThemeV1String
    {
        get
        {
            int c = Math.Clamp(Contrast, 0, 100);
            var codeId = CodexThemeService.ValidCodeThemeIds.Contains(CodeThemeId) ? CodeThemeId : "codex";
            var v = IsDark ? "dark" : "light";
            var op = OpaqueWindows ? "true" : "false";
            return $"codex-theme-v1:{{\"codeThemeId\":\"{codeId}\",\"theme\":{{\"accent\":\"{Accent}\",\"contrast\":{c},\"fonts\":{{\"code\":null,\"ui\":null}},\"ink\":\"{Ink}\",\"opaqueWindows\":{op},\"semanticColors\":{{\"diffAdded\":\"{DiffAdded}\",\"diffRemoved\":\"{DiffRemoved}\",\"skill\":\"{Skill}\"}},\"surface\":\"{Surface}\"}},\"variant\":\"{v}\"}}";
        }
    }
}

public sealed class CodexThemeCatalogPayload
{
    [JsonPropertyName("schemaVersion")] public int SchemaVersion { get; set; } = 1;
    [JsonPropertyName("updatedAt")] public string? UpdatedAt { get; set; }
    [JsonPropertyName("skins")] public List<CodexThemePack> Skins { get; set; } = new();
}

public sealed record CurrentCodexDesktopTheme(
    string AppearanceTheme,
    string CodeThemeId,
    string? Accent,
    string? Surface,
    string? Ink,
    string? MatchedPackId,
    string? MatchedPackName
);

public static class CodexThemeService
{
    public const string RemoteCatalogUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-catalog.json";
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(7) };

    public static readonly HashSet<string> ValidCodeThemeIds = new(StringComparer.OrdinalIgnoreCase)
    {
        "ayu", "catppuccin", "codex", "dracula", "everforest", "github", "gruvbox",
        "linear", "lobster", "material", "matrix", "monokai", "absolutely", "night-owl",
        "nord", "notion", "og", "oscurange", "one", "proof", "raycast", "rose-pine",
        "sentry", "solarized", "temple", "tokyo-night", "vercel", "vscode-plus", "xcode"
    };

    public static string InstalledCodexSkinsDir => Path.Combine(SettingsStore.DataDirectory, "codex-skins");

    public static readonly List<CodexThemePack> BuiltInPacks = new()
    {
        new() { Id = "codex-default-dark", Name = "Codex 官方暗黑", Subtitle = "OpenAI 原生液态玻璃暗黑主题", Category = "内置经典", Author = "OpenAI 官方", Variant = "dark", CodeThemeId = "codex", Accent = "#339CFF", Surface = "#181818", Ink = "#FFFFFF", Contrast = 60, OpaqueWindows = false, DiffAdded = "#40C977", DiffRemoved = "#FA423E", Skill = "#AD7BF9", BadgeText = "官方原生" },
        new() { Id = "codex-default-light", Name = "Codex 官方浅色", Subtitle = "OpenAI 原生纯净通透浅色主题", Category = "内置经典", Author = "OpenAI 官方", Variant = "light", CodeThemeId = "codex", Accent = "#339CFF", Surface = "#FFFFFF", Ink = "#1A1C1F", Contrast = 45, OpaqueWindows = false, DiffAdded = "#00A240", DiffRemoved = "#BA2623", Skill = "#924FF7", BadgeText = "官方原生" },
        new() { Id = "codex-tokyo-night", Name = "东京夜色 · Tokyo Night", Subtitle = "深邃靛蓝夜空 · 霓虹蓝紫高亮与高辨识代码色", Category = "极客暗黑", Variant = "dark", CodeThemeId = "tokyo-night", Accent = "#7AA2F7", Surface = "#1A1B26", Ink = "#C0CAF5", Contrast = 58, OpaqueWindows = true, DiffAdded = "#9ECE6A", DiffRemoved = "#F7768E", Skill = "#BB9AF7", BadgeText = "开发者最爱" },
        new() { Id = "codex-catppuccin-mocha", Name = "Catppuccin 莫兰迪暗夜", Subtitle = "柔雾炭黑底色 · 薰衣草紫高亮与低疲劳对比", Category = "极客暗黑", Variant = "dark", CodeThemeId = "catppuccin", Accent = "#CBA6F7", Surface = "#1E1E2E", Ink = "#CDD6F4", Contrast = 56, OpaqueWindows = true, DiffAdded = "#A6E3A1", DiffRemoved = "#F38BA8", Skill = "#F5C2E7", BadgeText = "温柔护眼" },
        new() { Id = "codex-catppuccin-latte", Name = "Catppuccin 拿铁浅色", Subtitle = "柔和薰衣草拿铁浅色 · 莫兰迪紫罗兰强调色", Category = "治愈浅色", Variant = "light", CodeThemeId = "catppuccin", Accent = "#7C3AED", Surface = "#E6E9F4", Ink = "#2A2E45", Contrast = 56, OpaqueWindows = true, DiffAdded = "#40A02B", DiffRemoved = "#D20F39", Skill = "#EA76CB", BadgeText = "清新浅色" },
        new() { Id = "codex-nord", Name = "Nord 北欧极昼", Subtitle = "冰川雾蓝暗夜 · 极简克制长时编码神器", Category = "极客暗黑", Variant = "dark", CodeThemeId = "nord", Accent = "#88C0D0", Surface = "#242933", Ink = "#ECEFF4", Contrast = 55, OpaqueWindows = true, DiffAdded = "#A3BE8C", DiffRemoved = "#BF616A", Skill = "#B48EAD", BadgeText = "极简冰川" }
    };

    public static readonly HashSet<string> BuiltInIds = new(BuiltInPacks.Select(p => p.Id), StringComparer.OrdinalIgnoreCase);

    public static readonly List<CodexThemePack> BundledStorePacks = new()
    {
        new() { Id = "codex-sakura", Name = "樱花物语 · Sakura", Subtitle = "日系樱粉柔白底色 · 玫瑰红高亮与紫樱技能色", Category = "治愈浅色", Variant = "light", CodeThemeId = "rose-pine", Accent = "#D93B72", Surface = "#FCE6F0", Ink = "#2D1520", Contrast = 56, OpaqueWindows = true, DiffAdded = "#16A34A", DiffRemoved = "#E11D48", Skill = "#A855F7", BadgeText = "人气爆款", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-sakura.codexskin.json" },
        new() { Id = "codex-cyberpunk", Name = "霓虹夜城 2077", Subtitle = "深空紫黑底色 · 赛博洋红高亮与荧光青技能色", Category = "极客暗黑", Variant = "dark", CodeThemeId = "dracula", Accent = "#FF2E93", Surface = "#0E0A1D", Ink = "#F4F1FF", Contrast = 62, OpaqueWindows = true, DiffAdded = "#00E5A0", DiffRemoved = "#FF4D6D", Skill = "#00E5FF", BadgeText = "赛博炫酷", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-cyberpunk.codexskin.json" },
        new() { Id = "codex-matrix", Name = "黑客矩阵 · Matrix", Subtitle = "纯黑终端绿 · 极客代码高亮与高对比度护眼", Category = "极客暗黑", Variant = "dark", CodeThemeId = "matrix", Accent = "#22C55E", Surface = "#070F0A", Ink = "#E6FBE9", Contrast = 64, OpaqueWindows = true, DiffAdded = "#4ADE80", DiffRemoved = "#F87171", Skill = "#2DD4BF", BadgeText = "极客必装", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-matrix.codexskin.json" },
        new() { Id = "codex-matcha", Name = "京都抹茶 · Everforest", Subtitle = "低饱和柔绿浅色 · 长时阅读与写代码零眼疲劳", Category = "治愈浅色", Variant = "light", CodeThemeId = "everforest", Accent = "#2D6E3E", Surface = "#E5EFE1", Ink = "#18261B", Contrast = 56, OpaqueWindows = true, DiffAdded = "#2F855A", DiffRemoved = "#C53030", Skill = "#7C3AED", BadgeText = "护眼推荐", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-matcha.codexskin.json" },
        new() { Id = "codex-rose-pine", Name = "玫瑰松林 · Rosé Pine", Subtitle = "暗紫丝绒夜色 · 珊瑚粉点缀与薰衣草技能色", Category = "极客暗黑", Variant = "dark", CodeThemeId = "rose-pine", Accent = "#EB6F92", Surface = "#191724", Ink = "#E0DEF4", Contrast = 58, OpaqueWindows = false, DiffAdded = "#9CCFD8", DiffRemoved = "#EB6F92", Skill = "#C4A7E7", BadgeText = "设计师最爱", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-rose-pine.codexskin.json" },
        new() { Id = "codex-obsidian-gold", Name = "极客黑金 · Obsidian", Subtitle = "黑曜石质感底色 · 香槟流金高亮与琥珀代码主题", Category = "极客暗黑", Variant = "dark", CodeThemeId = "oscurange", Accent = "#E5B54F", Surface = "#111115", Ink = "#F7F3E8", Contrast = 60, OpaqueWindows = true, DiffAdded = "#4ADE80", DiffRemoved = "#F87171", Skill = "#F59E0B", BadgeText = "黑金旗舰", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-obsidian-gold.codexskin.json" },
        new() { Id = "codex-ink-bamboo", Name = "水墨江南 · 宣纸青黛", Subtitle = "东方青竹宣纸底色 · 青黛主色与温润阅读体验", Category = "国风雅韵", Variant = "light", CodeThemeId = "notion", Accent = "#1F6E78", Surface = "#E8EDE5", Ink = "#162424", Contrast = 58, OpaqueWindows = true, DiffAdded = "#1E7F5C", DiffRemoved = "#C0392B", Skill = "#6D5CAE", BadgeText = "国风限定", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-ink-bamboo.codexskin.json" },
        new() { Id = "codex-gruvbox", Name = "暖调复古 · Gruvbox", Subtitle = "经典温暖暗褐底色 · 琥珀橘高亮与护眼低蓝光", Category = "极客暗黑", Variant = "dark", CodeThemeId = "gruvbox", Accent = "#FE8019", Surface = "#1D2021", Ink = "#EBDBB2", Contrast = 58, OpaqueWindows = true, DiffAdded = "#B8BB26", DiffRemoved = "#FB4934", Skill = "#D3869B", BadgeText = "经典护眼", DownloadUrl = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-gruvbox.codexskin.json" }
    };

    public static List<CodexThemePack> LoadInstalledCustomPacks(string? directory = null)
    {
        var dir = directory ?? InstalledCodexSkinsDir;
        var list = new List<CodexThemePack>();
        if (!Directory.Exists(dir)) return list;
        foreach (var file in Directory.EnumerateFiles(dir, "*.codexskin.json"))
        {
            try
            {
                var p = JsonSerializer.Deserialize<CodexThemePack>(File.ReadAllText(file));
                if (p is not null && !string.IsNullOrWhiteSpace(p.Id) && !BuiltInIds.Contains(p.Id)) list.Add(p);
            }
            catch { }
        }
        return list.OrderBy(p => p.Name, StringComparer.Ordinal).ToList();
    }

    public static void SaveInstalledPack(CodexThemePack pack, string? directory = null)
    {
        var dir = directory ?? InstalledCodexSkinsDir;
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, $"{SkinStoreService.SanitizeId(pack.Id)}.codexskin.json");
        File.WriteAllText(path, JsonSerializer.Serialize(pack, new JsonSerializerOptions { WriteIndented = true }), new UTF8Encoding(false));
    }

    public static void UninstallPack(string id, string? directory = null)
    {
        if (BuiltInIds.Contains(id)) return;
        var dir = directory ?? InstalledCodexSkinsDir;
        var path = Path.Combine(dir, $"{SkinStoreService.SanitizeId(id)}.codexskin.json");
        try { if (File.Exists(path)) File.Delete(path); } catch { }
    }

    public static async Task<(CodexThemePack Pack, bool FromCloud)> DownloadAndInstallPackAsync(CodexThemePack item, string? directory = null)
    {
        if (!string.IsNullOrWhiteSpace(item.DownloadUrl)
            && Uri.TryCreate(item.DownloadUrl, UriKind.Absolute, out var uri)
            && uri.Scheme == Uri.UriSchemeHttps)
        {
            try
            {
                var json = await Http.GetStringAsync(uri);
                var parsed = JsonSerializer.Deserialize<CodexThemePack>(json);
                if (parsed is not null && !string.IsNullOrWhiteSpace(parsed.Id))
                {
                    SaveInstalledPack(parsed, directory);
                    return (parsed, true);
                }
            }
            catch { }
        }
        SaveInstalledPack(item, directory);
        return (item, false);
    }

    public static async Task<(List<CodexThemePack> Packs, bool FromCloud)> FetchMergedCatalogAsync()
    {
        try
        {
            var json = await Http.GetStringAsync(RemoteCatalogUrl);
            var payload = JsonSerializer.Deserialize<CodexThemeCatalogPayload>(json);
            if (payload?.Skins is { Count: > 0 })
            {
                var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                var merged = new List<CodexThemePack>();
                foreach (var p in payload.Skins.Concat(BundledStorePacks))
                {
                    if (!string.IsNullOrWhiteSpace(p.Id) && seen.Add(p.Id)) merged.Add(p);
                }
                return (merged, true);
            }
        }
        catch { }
        return (BundledStorePacks.ToList(), false);
    }

    public static CodexThemePack? ParseCodexThemeV1String(string raw, string? customName = null)
    {
        var t = (raw ?? "").Trim();
        if (!t.StartsWith("codex-theme-v1:", StringComparison.Ordinal)) return null;
        try
        {
            using var doc = JsonDocument.Parse(t["codex-theme-v1:".Length..].Trim());
            var root = doc.RootElement;
            if (!root.TryGetProperty("theme", out var theme)) return null;
            var accent = theme.TryGetProperty("accent", out var a) ? a.GetString() : null;
            var surface = theme.TryGetProperty("surface", out var s) ? s.GetString() : null;
            var ink = theme.TryGetProperty("ink", out var i) ? i.GetString() : null;
            if (!IsHex(accent) || !IsHex(surface) || !IsHex(ink)) return null;
            var variant = root.TryGetProperty("variant", out var v) && string.Equals(v.GetString(), "light", StringComparison.OrdinalIgnoreCase) ? "light" : "dark";
            var rawCode = root.TryGetProperty("codeThemeId", out var c) ? c.GetString() ?? "codex" : "codex";
            var codeId = ValidCodeThemeIds.Contains(rawCode) ? rawCode : "codex";
            int contrast = theme.TryGetProperty("contrast", out var ct) && ct.TryGetInt32(out var cv) ? Math.Clamp(cv, 0, 100) : (variant == "dark" ? 60 : 45);
            bool opaque = !theme.TryGetProperty("opaqueWindows", out var op) || op.ValueKind != JsonValueKind.False;
            string diffAdd = variant == "dark" ? "#40C977" : "#00A240";
            string diffRem = variant == "dark" ? "#FA423E" : "#BA2623";
            string skill = variant == "dark" ? "#AD7BF9" : "#924FF7";
            if (theme.TryGetProperty("semanticColors", out var sem) && sem.ValueKind == JsonValueKind.Object)
            {
                if (sem.TryGetProperty("diffAdded", out var da) && IsHex(da.GetString())) diffAdd = da.GetString()!;
                if (sem.TryGetProperty("diffRemoved", out var dr) && IsHex(dr.GetString())) diffRem = dr.GetString()!;
                if (sem.TryGetProperty("skill", out var sk) && IsHex(sk.GetString())) skill = sk.GetString()!;
            }
            return new CodexThemePack
            {
                Id = $"imported-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}",
                Name = string.IsNullOrWhiteSpace(customName) ? $"导入皮肤 · {codeId}" : customName.Trim(),
                Subtitle = $"通过 codex-theme-v1 口令导入（{codeId}）",
                Category = variant == "dark" ? "极客暗黑" : "治愈浅色",
                Author = "用户导入",
                Variant = variant,
                CodeThemeId = codeId,
                Accent = accent!,
                Surface = surface!,
                Ink = ink!,
                Contrast = contrast,
                OpaqueWindows = opaque,
                DiffAdded = diffAdd,
                DiffRemoved = diffRem,
                Skill = skill,
                BadgeText = "口令导入"
            };
        }
        catch { return null; }
    }

    public static CurrentCodexDesktopTheme ReadCurrentDesktopTheme(string? codexHome = null, List<CodexThemePack>? installedPacks = null)
    {
        var home = codexHome ?? CodexCleanerService.DefaultCodexHome;
        var cfg = Path.Combine(home, "config.toml");
        var raw = File.Exists(cfg) ? File.ReadAllText(cfg) : "";
        var lines = raw.Replace("\r\n", "\n").Split('\n');

        string sec = "", appTheme = "system", darkCode = "codex", lightCode = "codex";
        string? dAcc = null, dSurf = null, dInk = null, lAcc = null, lSurf = null, lInk = null;
        foreach (var line in lines)
        {
            var t = line.Trim();
            if (string.IsNullOrEmpty(t) || t.StartsWith('#')) continue;
            if (t.StartsWith('[') && t.EndsWith(']') && !t.StartsWith("[[")) { sec = t[1..^1].Trim(); continue; }
            var eq = t.IndexOf('=');
            if (eq <= 0) continue;
            var k = t[..eq].Trim();
            var v = Unquote(t[(eq + 1)..]);
            if (sec == "desktop")
            {
                if (k == "appearanceTheme") appTheme = v;
                else if (k == "appearanceDarkCodeThemeId") darkCode = v;
                else if (k == "appearanceLightCodeThemeId") lightCode = v;
            }
            else if (sec == "desktop.appearanceDarkChromeTheme")
            {
                if (k == "accent") dAcc = v; else if (k == "surface") dSurf = v; else if (k == "ink") dInk = v;
            }
            else if (sec == "desktop.appearanceLightChromeTheme")
            {
                if (k == "accent") lAcc = v; else if (k == "surface") lSurf = v; else if (k == "ink") lInk = v;
            }
        }
        bool isLight = string.Equals(appTheme, "light", StringComparison.OrdinalIgnoreCase);
        var activeCode = isLight ? lightCode : darkCode;
        var activeAcc = isLight ? lAcc : dAcc;
        var activeSurf = isLight ? lSurf : dSurf;
        var activeInk = isLight ? lInk : dInk;
        var pool = installedPacks ?? BuiltInPacks.Concat(LoadInstalledCustomPacks()).ToList();
        var matched = pool.FirstOrDefault(p =>
            string.Equals(p.Variant, isLight ? "light" : "dark", StringComparison.OrdinalIgnoreCase)
            && string.Equals(p.CodeThemeId, activeCode, StringComparison.OrdinalIgnoreCase)
            && string.Equals(p.Surface, activeSurf ?? "", StringComparison.OrdinalIgnoreCase)
            && string.Equals(p.Accent, activeAcc ?? "", StringComparison.OrdinalIgnoreCase));
        return new CurrentCodexDesktopTheme(appTheme, activeCode, activeAcc, activeSurf, activeInk, matched?.Id, matched?.Name);
    }

    public static void ApplyToCodexDesktop(CodexThemePack pack, string? codexHome = null)
    {
        var home = codexHome ?? CodexCleanerService.DefaultCodexHome;
        Directory.CreateDirectory(home);
        var cfg = Path.Combine(home, "config.toml");
        var original = File.Exists(cfg) ? File.ReadAllText(cfg) : "";
        if (File.Exists(cfg)) File.Copy(cfg, Path.Combine(home, "config.toml.codexdeck.bak"), overwrite: true);
        var patched = PatchConfigToml(original, pack);
        File.WriteAllText(cfg, patched, new UTF8Encoding(false));
    }

    public static void ResetCodexDesktopToDefault(string? codexHome = null)
    {
        var home = codexHome ?? CodexCleanerService.DefaultCodexHome;
        var cfg = Path.Combine(home, "config.toml");
        if (!File.Exists(cfg)) return;
        File.Copy(cfg, Path.Combine(home, "config.toml.codexdeck.bak"), overwrite: true);
        File.WriteAllText(cfg, PatchConfigTomlReset(File.ReadAllText(cfg)), new UTF8Encoding(false));
    }

    public static string PatchConfigToml(string text, CodexThemePack pack)
    {
        bool isDark = pack.IsDark;
        var variant = isDark ? "dark" : "light";
        var codeKey = isDark ? "appearanceDarkCodeThemeId" : "appearanceLightCodeThemeId";
        var chromeTable = isDark ? "desktop.appearanceDarkChromeTheme" : "desktop.appearanceLightChromeTheme";
        var safeCode = ValidCodeThemeIds.Contains(pack.CodeThemeId) ? pack.CodeThemeId : "codex";
        int contrast = Math.Clamp(pack.Contrast, 0, 100);

        var res = RemoveSections(text, new[] { chromeTable });
        res = UpsertKeyInSection(res, "desktop", "appearanceTheme", $"\"{variant}\"");
        res = UpsertKeyInSection(res, "desktop", codeKey, $"\"{safeCode}\"");
        res = UpsertKeyInSection(res, "desktop", "accessibilityHighContrast", "false");

        var block = new[]
        {
            "",
            $"[{chromeTable}]",
            $"accent = \"{pack.Accent}\"",
            "accentSource = \"custom\"",
            $"contrast = {contrast}",
            $"ink = \"{pack.Ink}\"",
            $"opaqueWindows = {(pack.OpaqueWindows ? "true" : "false")}",
            $"surface = \"{pack.Surface}\"",
            "",
            $"[{chromeTable}.fonts]",
            "code = \"\"",
            "ui = \"\"",
            "",
            $"[{chromeTable}.semanticColors]",
            $"diffAdded = \"{pack.DiffAdded}\"",
            $"diffRemoved = \"{pack.DiffRemoved}\"",
            $"skill = \"{pack.Skill}\""
        };
        res = InsertBlockAfterSection(res, "desktop", block);
        return res.EndsWith('\n') ? res : res + "\n";
    }

    public static string PatchConfigTomlReset(string text)
    {
        var res = RemoveSections(text, new[] { "desktop.appearanceDarkChromeTheme", "desktop.appearanceLightChromeTheme" });
        res = UpsertKeyInSection(res, "desktop", "appearanceTheme", "\"system\"");
        res = UpsertKeyInSection(res, "desktop", "appearanceDarkCodeThemeId", "\"codex\"");
        res = UpsertKeyInSection(res, "desktop", "appearanceLightCodeThemeId", "\"codex\"");
        res = UpsertKeyInSection(res, "desktop", "accessibilityHighContrast", "\"system\"");
        return res.EndsWith('\n') ? res : res + "\n";
    }

    private static string RemoveSections(string text, string[] prefixes)
    {
        var lines = text.Replace("\r\n", "\n").Split('\n');
        var outList = new List<string>();
        bool skip = false;
        foreach (var line in lines)
        {
            var t = line.Trim();
            if (t.StartsWith('[') && t.EndsWith(']') && !t.StartsWith("[["))
            {
                var inner = t[1..^1].Trim();
                skip = prefixes.Any(p => inner == p || inner.StartsWith(p + ".", StringComparison.Ordinal));
                if (skip) continue;
            }
            if (!skip) outList.Add(line);
        }
        return string.Join("\n", outList);
    }

    private static string UpsertKeyInSection(string text, string section, string key, string rawVal)
    {
        var lines = string.IsNullOrEmpty(text) ? new List<string>() : text.Replace("\r\n", "\n").Split('\n').ToList();
        int? start = null;
        int end = lines.Count;
        for (int i = 0; i < lines.Count; i++)
        {
            var t = lines[i].Trim();
            if (t.StartsWith('[') && t.EndsWith(']') && !t.StartsWith("[["))
            {
                var inner = t[1..^1].Trim();
                if (start is not null) { end = i; break; }
                if (inner == section) start = i;
            }
        }
        var nl = $"{key} = {rawVal}";
        if (start is null)
        {
            if (lines.Count > 0 && !string.IsNullOrWhiteSpace(lines[^1])) lines.Add("");
            lines.Add($"[{section}]");
            lines.Add(nl);
            return string.Join("\n", lines);
        }
        for (int i = start.Value + 1; i < end; i++)
        {
            var t = lines[i].Trim();
            var eq = t.IndexOf('=');
            if (eq > 0 && t[..eq].Trim() == key) { lines[i] = nl; return string.Join("\n", lines); }
        }
        int ins = end;
        while (ins > start.Value + 1 && string.IsNullOrWhiteSpace(lines[ins - 1])) ins--;
        lines.Insert(ins, nl);
        return string.Join("\n", lines);
    }

    private static string InsertBlockAfterSection(string text, string section, string[] block)
    {
        var lines = text.Replace("\r\n", "\n").Split('\n').ToList();
        int? start = null;
        int end = lines.Count;
        for (int i = 0; i < lines.Count; i++)
        {
            var t = lines[i].Trim();
            if (t.StartsWith('[') && t.EndsWith(']') && !t.StartsWith("[["))
            {
                var inner = t[1..^1].Trim();
                if (start is not null) { end = i; break; }
                if (inner == section) start = i;
            }
        }
        int ins = end;
        while (ins > 0 && string.IsNullOrWhiteSpace(lines[ins - 1])) ins--;
        lines.InsertRange(ins, block.Append(""));
        return string.Join("\n", lines);
    }

    private static bool IsHex(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return false;
        var t = s.Trim();
        return t.Length == 7 && t[0] == '#' && uint.TryParse(t[1..], System.Globalization.NumberStyles.HexNumber, null, out _);
    }

    private static string Unquote(string raw)
    {
        var s = raw.Trim();
        if (s.Length >= 2 && ((s[0] == '"' && s[^1] == '"') || (s[0] == '\'' && s[^1] == '\''))) return s[1..^1];
        return s;
    }
}
