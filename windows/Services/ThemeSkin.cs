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

public static class ThemeSkinCatalog
{
    public static readonly ThemeSkinPalette[] All =
    {
        new(AppThemeSkin.Classic, "classic", "经典蓝", "#0A7AFF", "#3DA8FF", false),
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
