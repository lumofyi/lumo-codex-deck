using System.Text;

namespace CodexDeck.Services;

public sealed record CodexMcpServerConfig(string Name, bool Enabled, string Transport, string Target);
public sealed record CodexPluginConfig(string Name, bool Enabled)
{
    public string ShortName => Name.Split('@')[0];
}
public sealed record AgentsTemplatePreset(string Id, string Title, string Subtitle, string Snippet);

public sealed record CodexConfigSnapshot(
    string ConfigPath,
    bool ConfigExists,
    string Model,
    string ReasoningEffort,
    string ModelProvider,
    List<CodexMcpServerConfig> McpServers,
    List<CodexPluginConfig> Plugins,
    string AgentsPath,
    string AgentsContent
);

public static class CodexConfigService
{
    public static readonly (string Value, string Label)[] ReasoningEffortOptions =
    {
        ("low", "Low · 快速"),
        ("medium", "Medium · 均衡"),
        ("high", "High · 深度"),
        ("xhigh", "XHigh · 极限")
    };

    public static readonly string[] CommonModels =
    {
        "gpt-6.3-astra", "gpt-5.4", "gpt-5.3-codex", "gpt-5.2-codex", "o3", "o4-mini"
    };

    public static readonly AgentsTemplatePreset[] AgentsPresets =
    {
        new("zh_concise", "简体中文 + 简洁结论", "强制全程简体中文回答，先给结论再给关键改动",
            "\n## 语言与沟通规范\n- 所有回答、代码注释、文档与 Git 提交信息一律使用简体中文。\n- 先给核心结论和验证结果，避免冗长铺垫。\n"),
        new("verify_first", "先查后改 + 改完必测", "修改前必读源码，完成后必须跑通编译与测试",
            "\n## 工程质量准则\n- 修改任何代码前先阅读上下文与现有约定，禁止猜测接口。\n- 每次改动完成后必须执行编译、类型检查和单元测试并确认全部通过。\n"),
        new("git_safe", "Git 安全铁律", "禁止强推 main、禁止未确认删除用户文件",
            "\n## Git 与数据安全\n- 严禁对 main/master 分支执行 force push 或 reset --hard。\n- 严禁将密钥、个人邮箱、令牌写入仓库代码或文档。\n")
    };

    public static string DefaultCodexHome => CodexCleanerService.DefaultCodexHome;

    public static CodexConfigSnapshot LoadSnapshot(string? codexHome = null)
    {
        var home = codexHome ?? DefaultCodexHome;
        var cfgPath = Path.Combine(home, "config.toml");
        var agentsPath = Path.Combine(home, "AGENTS.md");
        bool exists = File.Exists(cfgPath);
        var raw = exists ? File.ReadAllText(cfgPath) : "";
        var agents = File.Exists(agentsPath) ? File.ReadAllText(agentsPath) : "";
        var (model, effort, provider, servers, plugins) = ParseConfigToml(raw);
        return new CodexConfigSnapshot(cfgPath, exists, model, effort, provider, servers, plugins, agentsPath, agents);
    }

    public static (string Model, string Effort, string Provider, List<CodexMcpServerConfig> McpServers, List<CodexPluginConfig> Plugins) ParseConfigToml(string text)
    {
        var lines = text.Replace("\r\n", "\n").Split('\n');
        string model = "", effort = "", provider = "";
        string sectionKind = "top";
        string sectionName = "";

        var mcpOrder = new List<string>();
        var mcpMap = new Dictionary<string, (bool Enabled, string? Url, string? Cmd)>(StringComparer.Ordinal);
        var pluginOrder = new List<string>();
        var pluginMap = new Dictionary<string, bool>(StringComparer.Ordinal);

        foreach (var rawLine in lines)
        {
            var trimmed = StripInlineComment(rawLine).Trim();
            if (string.IsNullOrEmpty(trimmed)) continue;

            if (trimmed.StartsWith('[') && trimmed.EndsWith(']') && !trimmed.StartsWith("[["))
            {
                var inner = trimmed[1..^1].Trim();
                var mcpName = ExtractTwoSegmentHeader(inner, "mcp_servers.");
                var pluginName = mcpName is null ? ExtractTwoSegmentHeader(inner, "plugins.") : null;
                if (mcpName is not null)
                {
                    sectionKind = "mcp";
                    sectionName = mcpName;
                    if (!mcpMap.ContainsKey(mcpName))
                    {
                        mcpOrder.Add(mcpName);
                        mcpMap[mcpName] = (true, null, null);
                    }
                }
                else if (pluginName is not null)
                {
                    sectionKind = "plugin";
                    sectionName = pluginName;
                    if (!pluginMap.ContainsKey(pluginName))
                    {
                        pluginOrder.Add(pluginName);
                        pluginMap[pluginName] = true;
                    }
                }
                else
                {
                    sectionKind = "other";
                    sectionName = "";
                }
                continue;
            }

            var eq = trimmed.IndexOf('=');
            if (eq <= 0) continue;
            var key = trimmed[..eq].Trim();
            var val = trimmed[(eq + 1)..].Trim();

            if (sectionKind == "top")
            {
                if (key == "model") model = Unquote(val);
                else if (key == "model_reasoning_effort") effort = Unquote(val);
                else if (key == "model_provider") provider = Unquote(val);
            }
            else if (sectionKind == "mcp" && mcpMap.TryGetValue(sectionName, out var d))
            {
                if (key == "enabled") d.Enabled = !string.Equals(val, "false", StringComparison.OrdinalIgnoreCase);
                else if (key == "url") d.Url = Unquote(val);
                else if (key == "command") d.Cmd = Unquote(val);
                mcpMap[sectionName] = d;
            }
            else if (sectionKind == "plugin" && pluginMap.ContainsKey(sectionName))
            {
                if (key == "enabled") pluginMap[sectionName] = !string.Equals(val, "false", StringComparison.OrdinalIgnoreCase);
            }
        }

        var servers = new List<CodexMcpServerConfig>();
        foreach (var name in mcpOrder)
        {
            var d = mcpMap[name];
            bool isHttp = !string.IsNullOrWhiteSpace(d.Url);
            var target = isHttp ? d.Url! : (!string.IsNullOrWhiteSpace(d.Cmd) ? Path.GetFileName(d.Cmd!) : "本地进程");
            servers.Add(new CodexMcpServerConfig(name, d.Enabled, isHttp ? "HTTP" : "Stdio", target));
        }

        var plugins = pluginOrder.Select(n => new CodexPluginConfig(n, pluginMap[n])).ToList();
        return (model, effort, provider, servers, plugins);
    }

    public static void SetMcpEnabled(string name, bool enabled, string? codexHome = null) =>
        UpdateSectionBool("mcp_servers.", name, "enabled", enabled, codexHome);

    public static void SetPluginEnabled(string name, bool enabled, string? codexHome = null) =>
        UpdateSectionBool("plugins.", name, "enabled", enabled, codexHome);

    public static void UpdateCoreModelSettings(string? model, string? reasoningEffort, string? codexHome = null)
    {
        var home = codexHome ?? DefaultCodexHome;
        Directory.CreateDirectory(home);
        var cfgPath = Path.Combine(home, "config.toml");
        var original = File.Exists(cfgPath) ? File.ReadAllText(cfgPath) : "";
        BackupIfExists(cfgPath, "config.toml.codexdeck.bak");

        var updated = original;
        if (!string.IsNullOrWhiteSpace(model))
            updated = UpsertTopLevelStringKey(updated, "model", model.Trim());
        if (!string.IsNullOrWhiteSpace(reasoningEffort))
            updated = UpsertTopLevelStringKey(updated, "model_reasoning_effort", reasoningEffort.Trim());
        File.WriteAllText(cfgPath, updated, new UTF8Encoding(false));
    }

    public static void SaveAgentsMarkdown(string content, string? codexHome = null)
    {
        var home = codexHome ?? DefaultCodexHome;
        Directory.CreateDirectory(home);
        var path = Path.Combine(home, "AGENTS.md");
        BackupIfExists(path, "AGENTS.md.codexdeck.bak");
        File.WriteAllText(path, content, new UTF8Encoding(false));
    }

    public static string PatchSectionBool(string text, string prefix, string targetName, string key, bool value)
    {
        var lines = text.Replace("\r\n", "\n").Split('\n').ToList();
        int? start = null;
        int end = lines.Count;
        for (int i = 0; i < lines.Count; i++)
        {
            var t = StripInlineComment(lines[i]).Trim();
            if (t.StartsWith('[') && t.EndsWith(']') && !t.StartsWith("[["))
            {
                if (start is not null) { end = i; break; }
                var inner = t[1..^1].Trim();
                var m = ExtractTwoSegmentHeader(inner, prefix);
                if (m == targetName) start = i;
            }
        }
        if (start is null) return text;
        var boolStr = value ? "true" : "false";
        for (int i = start.Value + 1; i < end; i++)
        {
            var t = StripInlineComment(lines[i]).Trim();
            var eq = t.IndexOf('=');
            if (eq > 0 && t[..eq].Trim() == key)
            {
                lines[i] = $"{key} = {boolStr}";
                return string.Join("\n", lines);
            }
        }
        lines.Insert(start.Value + 1, $"{key} = {boolStr}");
        return string.Join("\n", lines);
    }

    public static string UpsertTopLevelStringKey(string text, string key, string value)
    {
        var lines = string.IsNullOrEmpty(text) ? new List<string>() : text.Replace("\r\n", "\n").Split('\n').ToList();
        var escaped = value.Replace("\\", "\\\\").Replace("\"", "\\\"");
        var newLine = $"{key} = \"{escaped}\"";
        int firstSection = lines.Count;
        for (int i = 0; i < lines.Count; i++)
        {
            var t = StripInlineComment(lines[i]).Trim();
            if (t.StartsWith('[') && t.EndsWith(']')) { firstSection = i; break; }
            var eq = t.IndexOf('=');
            if (eq > 0 && t[..eq].Trim() == key)
            {
                lines[i] = newLine;
                return string.Join("\n", lines);
            }
        }
        lines.Insert(Math.Min(firstSection, lines.Count), newLine);
        return string.Join("\n", lines);
    }

    private static void UpdateSectionBool(string prefix, string targetName, string key, bool value, string? codexHome)
    {
        var home = codexHome ?? DefaultCodexHome;
        var cfgPath = Path.Combine(home, "config.toml");
        var original = File.Exists(cfgPath) ? File.ReadAllText(cfgPath) : "";
        BackupIfExists(cfgPath, "config.toml.codexdeck.bak");
        var patched = PatchSectionBool(original, prefix, targetName, key, value);
        File.WriteAllText(cfgPath, patched, new UTF8Encoding(false));
    }

    private static void BackupIfExists(string path, string backupName)
    {
        try
        {
            if (!File.Exists(path)) return;
            var bak = Path.Combine(Path.GetDirectoryName(path)!, backupName);
            File.Copy(path, bak, overwrite: true);
        }
        catch { }
    }

    private static string? ExtractTwoSegmentHeader(string inner, string prefix)
    {
        if (!inner.StartsWith(prefix, StringComparison.Ordinal)) return null;
        var rest = inner[prefix.Length..].Trim();
        if (string.IsNullOrEmpty(rest)) return null;
        if (rest.StartsWith('"'))
        {
            if (!rest.EndsWith('"') || rest.Length < 2) return null;
            var unq = rest[1..^1];
            return unq.Contains('"') ? null : unq;
        }
        return rest.Contains('.') ? null : rest;
    }

    private static string StripInlineComment(string line)
    {
        bool inQuote = false, escaped = false;
        char q = '"';
        var sb = new StringBuilder(line.Length);
        foreach (var ch in line)
        {
            if (inQuote)
            {
                sb.Append(ch);
                if (escaped) escaped = false;
                else if (ch == '\\' && q == '"') escaped = true;
                else if (ch == q) inQuote = false;
            }
            else
            {
                if (ch is '"' or '\'') { inQuote = true; q = ch; sb.Append(ch); }
                else if (ch == '#') break;
                else sb.Append(ch);
            }
        }
        return sb.ToString();
    }

    private static string Unquote(string raw)
    {
        var s = raw.Trim();
        if (s.Length >= 2 && ((s[0] == '"' && s[^1] == '"') || (s[0] == '\'' && s[^1] == '\'')))
            return s[1..^1];
        return s;
    }
}
