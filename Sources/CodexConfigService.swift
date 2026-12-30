import Foundation

/// 从 `~/.codex/config.toml` 解析的 MCP 服务器条目。
struct CodexMcpServerConfig: Identifiable, Equatable {
    let name: String
    let enabled: Bool
    let transport: String // "HTTP" | "Stdio"
    let target: String    // URL 或命令名（不含敏感请求头）

    var id: String { name }
}

/// 从 `~/.codex/config.toml` 解析的插件开关条目。
struct CodexPluginConfig: Identifiable, Equatable {
    let name: String
    let enabled: Bool

    var id: String { name }

    var shortName: String {
        name.split(separator: "@").first.map(String.init) ?? name
    }
}

/// `AGENTS.md` 实用预设模板。
struct AgentsTemplatePreset: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let snippet: String
}

/// `~/.codex/config.toml` + `AGENTS.md` 综合配置快照。
struct CodexConfigSnapshot: Equatable {
    let configPath: String
    let configExists: Bool
    let model: String
    let reasoningEffort: String
    let modelProvider: String
    let mcpServers: [CodexMcpServerConfig]
    let plugins: [CodexPluginConfig]
    let agentsPath: String
    let agentsContent: String
}

/// `~/.codex/config.toml` 与 `AGENTS.md` 零破坏可视化配置管理引擎：
/// - 写回前自动生成 `.codexdeck.bak` 备份；
/// - 仅对目标键或目标 `[mcp_servers.<name>]` / `[plugins."..."]` 区块做行级精确外科手术修改，完整保留注释、顺序、环境变量与鉴权头。
enum CodexConfigService {
    static let reasoningEffortOptions: [(value: String, label: String)] = [
        ("low", "Low · 快速"),
        ("medium", "Medium · 均衡"),
        ("high", "High · 深度"),
        ("xhigh", "XHigh · 极限")
    ]

    static let commonModels: [String] = [
        "gpt-6.3-astra",
        "gpt-5.4",
        "gpt-5.3-codex",
        "gpt-5.2-codex",
        "o3",
        "o4-mini"
    ]

    static let agentsPresets: [AgentsTemplatePreset] = [
        AgentsTemplatePreset(
            id: "zh_concise",
            title: "简体中文 + 简洁结论",
            subtitle: "强制全程简体中文回答，先给结论再给关键改动",
            snippet: "\n## 语言与沟通规范\n- 所有回答、代码注释、文档与 Git 提交信息一律使用简体中文。\n- 先给核心结论和验证结果，避免冗长铺垫。\n"
        ),
        AgentsTemplatePreset(
            id: "verify_first",
            title: "先查后改 + 改完必测",
            subtitle: "修改前必读源码，完成后必须跑通编译与测试",
            snippet: "\n## 工程质量准则\n- 修改任何代码前先阅读上下文与现有约定，禁止猜测接口。\n- 每次改动完成后必须执行编译、类型检查和单元测试并确认全部通过。\n"
        ),
        AgentsTemplatePreset(
            id: "git_safe",
            title: "Git 安全铁律",
            subtitle: "禁止强推 main、禁止未确认删除用户文件",
            snippet: "\n## Git 与数据安全\n- 严禁对 main/master 分支执行 force push 或 reset --hard。\n- 严禁将密钥、个人邮箱、令牌写入仓库代码或文档。\n"
        )
    ]

    static var defaultCodexHome: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    static func loadSnapshot(codexHome: URL? = nil) -> CodexConfigSnapshot {
        let home = codexHome ?? defaultCodexHome
        let cfgURL = home.appendingPathComponent("config.toml")
        let agentsURL = home.appendingPathComponent("AGENTS.md")

        let rawConfig = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
        let configExists = FileManager.default.fileExists(atPath: cfgURL.path)
        let agentsContent = (try? String(contentsOf: agentsURL, encoding: .utf8)) ?? ""

        let parsed = parseConfigToml(rawConfig)
        return CodexConfigSnapshot(
            configPath: cfgURL.path,
            configExists: configExists,
            model: parsed.model,
            reasoningEffort: parsed.reasoningEffort,
            modelProvider: parsed.modelProvider,
            mcpServers: parsed.mcpServers,
            plugins: parsed.plugins,
            agentsPath: agentsURL.path,
            agentsContent: agentsContent
        )
    }

    /// 解析 `config.toml` 的顶层模型字段、2 段 `[mcp_servers.<name>]` 与 `[plugins."..."]`。
    static func parseConfigToml(_ text: String) -> (
        model: String,
        reasoningEffort: String,
        modelProvider: String,
        mcpServers: [CodexMcpServerConfig],
        plugins: [CodexPluginConfig]
    ) {
        let lines = text.components(separatedBy: .newlines)
        var model = ""
        var effort = ""
        var provider = ""

        enum SectionKind {
            case top
            case mcp(String)
            case plugin(String)
            case other
        }

        struct McpDraft {
            var name: String
            var enabled: Bool = true
            var url: String?
            var command: String?
        }

        var current: SectionKind = .top
        var mcpOrder: [String] = []
        var mcpMap: [String: McpDraft] = [:]
        var pluginOrder: [String] = []
        var pluginMap: [String: Bool] = [:]

        for rawLine in lines {
            let trimmed = stripInlineComment(rawLine).trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && !trimmed.hasPrefix("[[") {
                let headerInner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if let mcpName = extractTwoSegmentHeader(headerInner, prefix: "mcp_servers.") {
                    current = .mcp(mcpName)
                    if mcpMap[mcpName] == nil {
                        mcpOrder.append(mcpName)
                        mcpMap[mcpName] = McpDraft(name: mcpName)
                    }
                } else if let pluginName = extractTwoSegmentHeader(headerInner, prefix: "plugins.") {
                    current = .plugin(pluginName)
                    if pluginMap[pluginName] == nil {
                        pluginOrder.append(pluginName)
                        pluginMap[pluginName] = true
                    }
                } else {
                    current = .other
                }
                continue
            }

            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eqIdx].trimmingCharacters(in: .whitespaces)
            let val = trimmed[trimmed.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)

            switch current {
            case .top:
                if key == "model" { model = unquoteTomlString(val) }
                else if key == "model_reasoning_effort" { effort = unquoteTomlString(val) }
                else if key == "model_provider" { provider = unquoteTomlString(val) }
            case .mcp(let name):
                guard var draft = mcpMap[name] else { continue }
                if key == "enabled" {
                    draft.enabled = (val.lowercased() != "false")
                } else if key == "url" {
                    draft.url = unquoteTomlString(val)
                } else if key == "command" {
                    draft.command = unquoteTomlString(val)
                }
                mcpMap[name] = draft
            case .plugin(let name):
                if key == "enabled" {
                    pluginMap[name] = (val.lowercased() != "false")
                }
            case .other:
                break
            }
        }

        let servers: [CodexMcpServerConfig] = mcpOrder.compactMap { name in
            guard let d = mcpMap[name] else { return nil }
            let isHttp = d.url != nil && !(d.url?.isEmpty ?? true)
            let target: String
            if let u = d.url, !u.isEmpty {
                target = u
            } else if let c = d.command, !c.isEmpty {
                target = URL(fileURLWithPath: c).lastPathComponent
            } else {
                target = "本地进程"
            }
            return CodexMcpServerConfig(
                name: d.name,
                enabled: d.enabled,
                transport: isHttp ? "HTTP" : "Stdio",
                target: target
            )
        }

        let plugins: [CodexPluginConfig] = pluginOrder.compactMap { name in
            guard let en = pluginMap[name] else { return nil }
            return CodexPluginConfig(name: name, enabled: en)
        }

        return (model, effort, provider, servers, plugins)
    }

    /// 精确切换 `[mcp_servers.<name>]` 的 `enabled` 布尔值，写回前自动备份。
    static func setMcpEnabled(name: String, enabled: Bool, codexHome: URL? = nil) throws {
        try updateSectionBool(prefix: "mcp_servers.", targetName: name, key: "enabled", value: enabled, codexHome: codexHome)
    }

    /// 精确切换 `[plugins."<name>"]` 的 `enabled` 布尔值，写回前自动备份。
    static func setPluginEnabled(name: String, enabled: Bool, codexHome: URL? = nil) throws {
        try updateSectionBool(prefix: "plugins.", targetName: name, key: "enabled", value: enabled, codexHome: codexHome)
    }

    /// 精确更新顶层 `model` 与 `model_reasoning_effort`，写回前自动备份。
    static func updateCoreModelSettings(model: String?, reasoningEffort: String?, codexHome: URL? = nil) throws {
        let home = codexHome ?? defaultCodexHome
        let cfgURL = home.appendingPathComponent("config.toml")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let original = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
        try backupFileIfExists(cfgURL, backupName: "config.toml.codexdeck.bak")

        var updated = original
        if let m = model?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            updated = upsertTopLevelStringKey(in: updated, key: "model", value: m)
        }
        if let eff = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines), !eff.isEmpty {
            updated = upsertTopLevelStringKey(in: updated, key: "model_reasoning_effort", value: eff)
        }
        try updated.write(to: cfgURL, atomically: true, encoding: .utf8)
    }

    /// 保存 `~/.codex/AGENTS.md`（写回前自动备份）。
    static func saveAgentsMarkdown(_ content: String, codexHome: URL? = nil) throws {
        let home = codexHome ?? defaultCodexHome
        let agentsURL = home.appendingPathComponent("AGENTS.md")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try backupFileIfExists(agentsURL, backupName: "AGENTS.md.codexdeck.bak")
        try content.write(to: agentsURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Surgical TOML Patching Helpers

    private static func backupFileIfExists(_ fileURL: URL, backupName: String) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return }
        let bakURL = fileURL.deletingLastPathComponent().appendingPathComponent(backupName)
        if fm.fileExists(atPath: bakURL.path) {
            try? fm.removeItem(at: bakURL)
        }
        try? fm.copyItem(at: fileURL, to: bakURL)
    }

    static func patchSectionBool(in text: String, prefix: String, targetName: String, key: String, value: Bool) -> String {
        var lines = text.components(separatedBy: "\n")
        var sectionStart: Int?
        var sectionEnd = lines.count

        for i in 0..<lines.count {
            let trimmed = stripInlineComment(lines[i]).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && !trimmed.hasPrefix("[[") {
                if sectionStart != nil {
                    sectionEnd = i
                    break
                }
                let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if let matched = extractTwoSegmentHeader(inner, prefix: prefix), matched == targetName {
                    sectionStart = i
                }
            }
        }

        guard let start = sectionStart else { return text }
        let boolStr = value ? "true" : "false"
        for i in (start + 1)..<sectionEnd {
            let trimmed = stripInlineComment(lines[i]).trimmingCharacters(in: .whitespaces)
            if let eq = trimmed.firstIndex(of: "=") {
                let k = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
                if k == key {
                    lines[i] = "\(key) = \(boolStr)"
                    return lines.joined(separator: "\n")
                }
            }
        }
        // 区块内原本未写 `enabled`（默认 true），直接插在节头下一行
        lines.insert("\(key) = \(boolStr)", at: start + 1)
        return lines.joined(separator: "\n")
    }

    static func upsertTopLevelStringKey(in text: String, key: String, value: String) -> String {
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let newLine = "\(key) = \"\(escaped)\""

        var firstSectionIdx = lines.count
        for i in 0..<lines.count {
            let trimmed = stripInlineComment(lines[i]).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                firstSectionIdx = i
                break
            }
            if let eq = trimmed.firstIndex(of: "=") {
                let k = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
                if k == key {
                    lines[i] = newLine
                    return lines.joined(separator: "\n")
                }
            }
        }
        lines.insert(newLine, at: min(firstSectionIdx, lines.count))
        return lines.joined(separator: "\n")
    }

    private static func updateSectionBool(prefix: String, targetName: String, key: String, value: Bool, codexHome: URL?) throws {
        let home = codexHome ?? defaultCodexHome
        let cfgURL = home.appendingPathComponent("config.toml")
        let original = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
        try backupFileIfExists(cfgURL, backupName: "config.toml.codexdeck.bak")
        let patched = patchSectionBool(in: original, prefix: prefix, targetName: targetName, key: key, value: value)
        try patched.write(to: cfgURL, atomically: true, encoding: .utf8)
    }

    private static func extractTwoSegmentHeader(_ inner: String, prefix: String) -> String? {
        guard inner.hasPrefix(prefix) else { return nil }
        let rest = String(inner.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        // 处理带引号的键名，如 plugins."codex-app-tools@openai-bundled"
        if rest.hasPrefix("\"") {
            guard rest.hasSuffix("\"") && rest.count >= 2 else { return nil }
            let unquoted = String(rest.dropFirst().dropLast())
            // 如果后面还跟着 `.subtable`，rest 不会直接以 `"` 结尾
            return unquoted.contains("\"") ? nil : unquoted
        }
        // 非引号键若包含 `.` 则为子表（如 node_repl.env / pachat.http_headers），跳过
        if rest.contains(".") { return nil }
        return rest
    }

    private static func stripInlineComment(_ line: String) -> String {
        var inQuote = false
        var quoteChar: Character = "\""
        var escaped = false
        var out = ""
        for ch in line {
            if inQuote {
                out.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" && quoteChar == "\"" {
                    escaped = true
                } else if ch == quoteChar {
                    inQuote = false
                }
            } else {
                if ch == "\"" || ch == "'" {
                    inQuote = true
                    quoteChar = ch
                    out.append(ch)
                } else if ch == "#" {
                    break
                } else {
                    out.append(ch)
                }
            }
        }
        return out
    }

    private static func unquoteTomlString(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            return s.count >= 2 ? String(s.dropFirst().dropLast()) : ""
        }
        return s
    }
}
