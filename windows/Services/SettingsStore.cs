using System.Text.Json;
using Microsoft.Win32;

namespace CodexDeck.Services;

public enum UsageMode
{
    Desktop,
    Cli
}

public sealed class UserSettings
{
    public string UsageMode { get; set; } = "desktop";
    public bool AutoCheckUpdates { get; set; } = true;
    public string InsightsTab { get; set; } = "usage";
    public bool DailyWakeUpEnabled { get; set; } = false;
    public int DailyWakeUpHour { get; set; } = 8;
    public int DailyWakeUpMinute { get; set; } = 0;
    public string DailyWakeUpScope { get; set; } = "active";
    public string? DailyWakeUpLastDayKey { get; set; }
    public string? DailyWakeUpLastStatus { get; set; }
    public bool SeamlessModeEnabled { get; set; } = false;
    public bool AutoRelayEnabled { get; set; } = false;
    public string AutoRelayStrategy { get; set; } = "resetFirst";
    public string? PreferredAccountKey { get; set; }
    public bool WideDashboardMode { get; set; } = false;
    public string ThemeSkin { get; set; } = "classic";
    public string AppearanceMode { get; set; } = "system";
    public List<double> AutoRelayTimestamps { get; set; } = new();
}

public static class SettingsStore
{
    public const string BackgroundArgument = "--background";
    private const string RunRegistryPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValueName = "LumoCodexDeck";

    public static string DataDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LumoCodexDeck");

    private static string SettingsPath => Path.Combine(DataDirectory, "settings.json");

    public static UserSettings Load()
    {
        try
        {
            if (File.Exists(SettingsPath))
            {
                var parsed = JsonSerializer.Deserialize<UserSettings>(File.ReadAllText(SettingsPath));
                if (parsed is not null) return parsed;
            }
        }
        catch { }
        return new UserSettings();
    }

    public static void Save(UserSettings settings)
    {
        try
        {
            Directory.CreateDirectory(DataDirectory);
            var json = JsonSerializer.Serialize(settings, new JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(SettingsPath, json);
        }
        catch { }
    }

    public static UsageMode ParseMode(string? raw) =>
        string.Equals(raw, "cli", StringComparison.OrdinalIgnoreCase) ? UsageMode.Cli : UsageMode.Desktop;

    public static bool IsLaunchAtStartupEnabled()
    {
        if (!OperatingSystem.IsWindows()) return false;
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, writable: false);
            if (key?.GetValue(RunValueName) is not string val || string.IsNullOrWhiteSpace(val)) return false;
            // 只迁移本程序旧版生成的自启命令，保留用户指定的其他路径或参数。
            if (Environment.ProcessPath is string exe && string.Equals(val, $"\"{exe}\"", StringComparison.OrdinalIgnoreCase))
            {
                using var writable = Registry.CurrentUser.OpenSubKey(RunRegistryPath, writable: true);
                writable?.SetValue(RunValueName, $"{val} {BackgroundArgument}");
            }
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static bool SetLaunchAtStartup(bool enabled)
    {
        if (!OperatingSystem.IsWindows()) return false;
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, writable: true)
                            ?? Registry.CurrentUser.CreateSubKey(RunRegistryPath);
            if (key is null) return false;
            if (enabled)
            {
                var exePath = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "CodexDeck.exe");
                key.SetValue(RunValueName, $"\"{exePath}\" {BackgroundArgument}");
            }
            else
            {
                key.DeleteValue(RunValueName, throwOnMissingValue: false);
            }
            return IsLaunchAtStartupEnabled();
        }
        catch
        {
            return IsLaunchAtStartupEnabled();
        }
    }
}
