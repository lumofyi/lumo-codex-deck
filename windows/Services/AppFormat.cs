using System.Globalization;

namespace CodexDeck.Services;

public static class AppFormat
{
    public static string Time(DateTimeOffset date) =>
        date.ToLocalTime().ToString("HH:mm", CultureInfo.InvariantCulture);

    public static string ShortResetDate(double unixSeconds) =>
        DateTimeOffset.FromUnixTimeSeconds((long)unixSeconds).ToLocalTime().ToString("M/d HH:mm", CultureInfo.InvariantCulture);

    public static string LongDateTime(DateTimeOffset date)
    {
        var local = date.ToLocalTime();
        return $"{local.Month}月{local.Day}日 {local:HH:mm}";
    }

    public static string RelativeAge(DateTimeOffset date, DateTimeOffset? now = null)
    {
        var reference = now ?? DateTimeOffset.Now;
        var seconds = Math.Max(0, (reference - date).TotalSeconds);
        if (seconds < 60) return "刚刚";
        if (seconds < 3600) return $"{(int)(seconds / 60)} 分钟前";
        if (seconds < 86400) return $"{(int)(seconds / 3600)} 小时前";
        return $"{(int)(seconds / 86400)} 天前";
    }

    public static string Countdown(double unixSeconds, DateTimeOffset? now = null)
    {
        var reference = now ?? DateTimeOffset.Now;
        var seconds = (long)(unixSeconds - reference.ToUnixTimeSeconds());
        if (seconds <= 0) return "即将重置";
        var days = seconds / 86400;
        var hours = (seconds % 86400) / 3600;
        var minutes = (seconds % 3600) / 60;
        if (days > 0) return hours > 0 ? $"{days} 天 {hours} 小时后" : $"{days} 天后";
        if (hours > 0) return minutes > 0 ? $"{hours} 小时 {minutes} 分后" : $"{hours} 小时后";
        return $"{Math.Max(1, minutes)} 分钟后";
    }

    public static string? ResetText(double? unixSeconds, DateTimeOffset? now = null)
    {
        if (unixSeconds is null || unixSeconds.Value <= 0) return null;
        var reference = (now ?? DateTimeOffset.Now).ToLocalTime();
        var target = DateTimeOffset.FromUnixTimeSeconds((long)unixSeconds.Value).ToLocalTime();
        if (target <= reference) return "待刷新";
        var time = target.ToString("HH:mm", CultureInfo.InvariantCulture);
        if (target.Date == reference.Date)
            return $"{time} 重置";
        if (target.Year == reference.Year || (target - reference).TotalDays < 180)
            return $"{target.Month}月{target.Day}日 {time} 重置";
        return $"{target.Year}年{target.Month}月{target.Day}日 {time} 重置";
    }

    public static string ShortMessage(string text)
    {
        if (string.IsNullOrEmpty(text)) return "";
        var firstLine = text.Split('\n', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()?.Trim() ?? text.Trim();
        return firstLine.Length > 90 ? firstLine[..90] + "…" : firstLine;
    }
}
