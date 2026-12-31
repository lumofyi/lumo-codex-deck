using CodexDeck.Services;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.UI;

namespace CodexDeck;

public sealed partial class MainWindow
{
    private List<SessionRecord> _sessionRecords = new();
    private bool _sessionsLoading;
    private string _sessionSearch = "";
    private string _sessionSort = "recent"; // recent | cost | speed | dur
    private bool _showSessionSubagents;
    private string? _selectedSessionId;

    private CodexDiskScanSummary? _diskScanSummary;
    private int _cleanRetentionDays = 14;
    private readonly HashSet<CodexCleanCategoryId> _selectedCleanCats = new(
        Enum.GetValues<CodexCleanCategoryId>().Where(c => c != CodexCleanCategoryId.OldSessions));

    private CodexConfigSnapshot? _configSnapshot;
    private CodexHealthReport? _healthReport;

    // MARK: - Sessions Explorer

    private async Task EnsureSessionsLoadedAsync(bool force)
    {
        if (_sessionsLoading) return;
        if (!force && _sessionRecords.Count > 0) { RenderSessionsView(); return; }
        _sessionsLoading = true;
        SessionsSummaryText.Text = "正在流式索引本地 Codex 会话（响应时间 / Token 速度 / 技能 / MCP）…";
        try
        {
            var loaded = await Task.Run(() => SessionHistoryService.LoadSessions(90, 300));
            _sessionRecords = loaded;
        }
        finally
        {
            _sessionsLoading = false;
            RenderSessionsView();
        }
    }

    private void OnRefreshSessionsClicked(object sender, RoutedEventArgs e) => _ = EnsureSessionsLoadedAsync(force: true);
    private void OnSessionSearchChanged(object sender, TextChangedEventArgs e) { _sessionSearch = SessionSearchBox.Text?.Trim() ?? ""; RenderSessionsView(); }
    private void OnToggleSessionSubagentsClicked(object sender, RoutedEventArgs e) { _showSessionSubagents = !_showSessionSubagents; RenderSessionsView(); }
    private void OnSessSortRecentClicked(object sender, RoutedEventArgs e) { _sessionSort = "recent"; RenderSessionsView(); }
    private void OnSessSortCostClicked(object sender, RoutedEventArgs e) { _sessionSort = "cost"; RenderSessionsView(); }
    private void OnSessSortSpeedClicked(object sender, RoutedEventArgs e) { _sessionSort = "speed"; RenderSessionsView(); }
    private void OnSessSortDurClicked(object sender, RoutedEventArgs e) { _sessionSort = "dur"; RenderSessionsView(); }

    private void RenderSessionsView()
    {
        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        SessSortRecentBtn.Style = _sessionSort == "recent" ? accentStyle : null;
        SessSortCostBtn.Style = _sessionSort == "cost" ? accentStyle : null;
        SessSortSpeedBtn.Style = _sessionSort == "speed" ? accentStyle : null;
        SessSortDurBtn.Style = _sessionSort == "dur" ? accentStyle : null;
        SessionsSubagentBtn.Content = _showSessionSubagents ? "含子审核" : "隐藏审核";

        var q = _sessionSearch.ToLowerInvariant();
        IEnumerable<SessionRecord> list = _sessionRecords.Where(s =>
            (_showSessionSubagents || !s.IsSubagent)
            && (string.IsNullOrEmpty(q) || s.SearchText.Contains(q, StringComparison.Ordinal)));

        list = _sessionSort switch
        {
            "cost" => list.OrderByDescending(s => s.EstimatedCostUsd),
            "speed" => list.OrderByDescending(s => s.OutputTokensPerSecond ?? 0),
            "dur" => list.OrderByDescending(s => s.ActiveDurationSeconds),
            _ => list.OrderByDescending(s => s.EndedAt)
        };
        var items = list.Take(100).ToList();

        var firstResps = items.Where(s => s.AvgFirstResponseSeconds.HasValue).Select(s => s.AvgFirstResponseSeconds!.Value).ToList();
        var speeds = items.Where(s => s.OutputTokensPerSecond.HasValue).Select(s => s.OutputTokensPerSecond!.Value).ToList();
        var avgFirstStr = firstResps.Count > 0 ? SessionHistoryService.FormatDuration(firstResps.Average()) : "--";
        var avgSpeedStr = speeds.Count > 0 ? SessionHistoryService.FormatSpeed(speeds.Average()) : "--";
        SessionsSummaryText.Text = $"匹配 {items.Count} 条会话 · 平均首响 {avgFirstStr} · 平均输出 {avgSpeedStr}";

        var selected = items.FirstOrDefault(s => s.Id == _selectedSessionId) ?? items.FirstOrDefault();
        _selectedSessionId = selected?.Id;

        SessionsListPanel.Children.Clear();
        foreach (var sess in items)
        {
            bool isSel = selected is not null && sess.Id == selected.Id;
            var card = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(10, 8, 10, 8),
                CornerRadius = new CornerRadius(8),
                BorderThickness = new Thickness(1),
                BorderBrush = (Brush)Application.Current.Resources[isSel ? "AccentFillColorDefaultBrush" : "CardStrokeColorDefaultBrush"]
            };
            var st = new StackPanel { Spacing = 3 };
            var r1 = new Grid();
            r1.Children.Add(new TextBlock { Text = sess.Title, FontSize = 11.5, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 0, 56, 0) });
            r1.Children.Add(new TextBlock { Text = TokenStatsService.FormatUsd(sess.EstimatedCostUsd), FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.Bold, HorizontalAlignment = HorizontalAlignment.Right });
            st.Children.Add(r1);
            st.Children.Add(new TextBlock
            {
                Text = $"{sess.ProjectName} · {sess.Model} · {TokenStatsService.FormatTokens(sess.TotalTokens)}",
                FontSize = 10,
                Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            var metaLine = $"首响 {(sess.AvgFirstResponseSeconds is double f ? SessionHistoryService.FormatDuration(f) : "--")} · {SessionHistoryService.FormatSpeed(sess.OutputTokensPerSecond)} · 活跃 {SessionHistoryService.FormatDuration(sess.ActiveDurationSeconds)}";
            if (sess.Skills.Count > 0) metaLine += $" · 技能{sess.Skills.Count}";
            if (sess.McpServers.Count > 0) metaLine += $" · MCP{sess.McpServers.Count}";
            st.Children.Add(new TextBlock { Text = metaLine, FontSize = 9.5, Foreground = (Brush)Application.Current.Resources["TextFillColorTertiaryBrush"], TextTrimming = TextTrimming.CharacterEllipsis });
            card.Content = st;
            var capturedId = sess.Id;
            card.Click += (_, _) => { _selectedSessionId = capturedId; RenderSessionsView(); };
            SessionsListPanel.Children.Add(card);
        }

        SessionDetailPanel.Children.Clear();
        if (selected is null)
        {
            SessionDetailPanel.Children.Add(new TextBlock { Text = "暂无可展示的会话记录", Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"] });
            return;
        }
        RenderSessionDetail(selected);
    }

    private void RenderSessionDetail(SessionRecord s)
    {
        var acctMatch = _accounts.FirstOrDefault(a => a.UniqueId == s.AccountKey || a.AccountKey == s.AccountKey);
        var acctName = acctMatch?.DisplayName ?? (string.IsNullOrEmpty(s.AccountKey) ? "未归属会话" : "历史账号");

        var headCard = new Border
        {
            Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(12)
        };
        var headGrid = new Grid { ColumnSpacing = 8 };
        headGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var info = new StackPanel { Spacing = 3 };
        info.Children.Add(new TextBlock { Text = s.Title, FontSize = 14, FontWeight = Microsoft.UI.Text.FontWeights.Bold, TextWrapping = TextWrapping.Wrap });
        info.Children.Add(new TextBlock { Text = $"{s.ProjectName} · {acctName} · {s.Model} · 日志 {CodexCleanerService.FormatBytes(s.FileSizeBytes)}", FontSize = 10.5, Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"] });
        Grid.SetColumn(info, 0);
        headGrid.Children.Add(info);

        var copyBtn = new Button { Content = "复制 Markdown 复盘", Style = (Style)Application.Current.Resources["AccentButtonStyle"], Padding = new Thickness(10, 4, 10, 4), FontSize = 11 };
        copyBtn.Click += (_, _) =>
        {
            var msgs = SessionHistoryService.LoadTranscript(s.FilePath, 80);
            var md = SessionHistoryService.BuildMarkdownReport(s, acctName, msgs);
            var pkg = new DataPackage();
            pkg.SetText(md);
            Clipboard.SetContent(pkg);
            SessionsSummaryText.Text = "已复制完整 Markdown 复盘文档到剪贴板";
        };
        Grid.SetColumn(copyBtn, 1);
        headGrid.Children.Add(copyBtn);
        headCard.Child = headGrid;
        SessionDetailPanel.Children.Add(headCard);

        // 6 指标网格
        var metricsText =
            $"• 平均首响：{(s.AvgFirstResponseSeconds is double fr ? SessionHistoryService.FormatDuration(fr) : "--")}（共 {s.TurnCount} 轮）\n"
            + $"• 平均单轮耗时：{(s.AvgTurnDurationSeconds is double td ? SessionHistoryService.FormatDuration(td) : "--")}（最长 {(s.MaxTurnDurationSeconds is double mx ? SessionHistoryService.FormatDuration(mx) : "--")}）\n"
            + $"• 持续时间：活跃 {SessionHistoryService.FormatDuration(s.ActiveDurationSeconds)} / 总跨度 {SessionHistoryService.FormatDuration(s.WallDurationSeconds)}\n"
            + $"• Token 速度：输出 {SessionHistoryService.FormatSpeed(s.OutputTokensPerSecond)} · 总吞吐 {SessionHistoryService.FormatSpeed(s.TotalTokensPerSecond)}\n"
            + $"• Token 消耗：{TokenStatsService.FormatTokens(s.TotalTokens)}（输出 {TokenStatsService.FormatTokens(s.OutputTokens)} · 缓存命中 {(s.CacheHitRate is int cr ? $"{cr}%" : "--")}）\n"
            + $"• API 折算价值：{TokenStatsService.FormatUsd(s.EstimatedCostUsd)}（{TokenStatsService.FormatCny(s.EstimatedCostUsd)} · 缓存省 {TokenStatsService.FormatUsd(s.CacheSavedUsd)}）";
        SessionDetailPanel.Children.Add(MakeDetailSection("核心效率与消耗指标", metricsText));

        var skillsText = s.Skills.Count == 0
            ? "本会话未显式加载 SKILL.md"
            : string.Join("   ", s.Skills.OrderByDescending(kv => kv.Value).Select(kv => $"[{kv.Key} ×{kv.Value}]"));
        SessionDetailPanel.Children.Add(MakeDetailSection("调用技能（Skills）", skillsText));

        var mcpPart = s.McpServers.Count == 0
            ? "无 MCP 服务调用"
            : "MCP 服务：" + string.Join("  ", s.McpServers.OrderByDescending(kv => kv.Value).Select(kv => $"[{kv.Key} ×{kv.Value}]"));
        var toolPart = s.ToolCalls.Count == 0
            ? ""
            : "\n高频工具：" + string.Join("  ", s.ToolCalls.OrderByDescending(kv => kv.Value).Take(8).Select(kv => $"{kv.Key}×{kv.Value}"));
        SessionDetailPanel.Children.Add(MakeDetailSection($"调用 MCP 与工具（共 {s.TotalToolCallCount} 次）", mcpPart + toolPart));

        var msgsPreview = SessionHistoryService.LoadTranscript(s.FilePath, 10);
        if (msgsPreview.Count > 0)
        {
            var dlg = string.Join("\n\n", msgsPreview.Select(m => $"{(m.Role == "user" ? "【用户】" : "【Codex】")} {(m.Text.Length > 260 ? m.Text[..260] + "…" : m.Text)}"));
            SessionDetailPanel.Children.Add(MakeDetailSection("对话摘录预览", dlg));
        }
    }

    private Border MakeDetailSection(string title, string body)
    {
        var b = new Border
        {
            Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(12)
        };
        var st = new StackPanel { Spacing = 5 };
        st.Children.Add(new TextBlock { Text = title, FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        st.Children.Add(new TextBlock { Text = body, FontSize = 11, TextWrapping = TextWrapping.Wrap, Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"] });
        b.Child = st;
        return b;
    }

    // MARK: - Disk Cleaner

    private void OnCleanRet7Clicked(object sender, RoutedEventArgs e) { _cleanRetentionDays = 7; _ = ScanDiskAsync(); }
    private void OnCleanRet14Clicked(object sender, RoutedEventArgs e) { _cleanRetentionDays = 14; _ = ScanDiskAsync(); }
    private void OnCleanRet30Clicked(object sender, RoutedEventArgs e) { _cleanRetentionDays = 30; _ = ScanDiskAsync(); }
    private void OnCleanRet0Clicked(object sender, RoutedEventArgs e) { _cleanRetentionDays = 0; _ = ScanDiskAsync(); }
    private void OnRescanDiskClicked(object sender, RoutedEventArgs e) => _ = ScanDiskAsync();

    private async Task ScanDiskAsync()
    {
        CleanerHeaderSummary.Text = "正在扫描 ~/.codex 占用…";
        var days = _cleanRetentionDays;
        _diskScanSummary = await Task.Run(() => CodexCleanerService.Scan(days));
        RenderDiskCleaner();
    }

    private void RenderDiskCleaner()
    {
        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        CleanRet7Btn.Style = _cleanRetentionDays == 7 ? accentStyle : null;
        CleanRet14Btn.Style = _cleanRetentionDays == 14 ? accentStyle : null;
        CleanRet30Btn.Style = _cleanRetentionDays == 30 ? accentStyle : null;
        CleanRet0Btn.Style = _cleanRetentionDays == 0 ? accentStyle : null;

        if (_diskScanSummary is null) return;
        var chosenBytes = _diskScanSummary.Categories.Where(c => _selectedCleanCats.Contains(c.Category)).Sum(c => c.ReclaimableBytes);
        CleanerHeaderSummary.Text = $"总计 {CodexCleanerService.FormatBytes(_diskScanSummary.TotalBytes)} · 已选可释放 {CodexCleanerService.FormatBytes(chosenBytes)}";
        CleanSelectedBtn.IsEnabled = chosenBytes > 0;
        CleanSelectedBtn.Content = $"一键释放 {CodexCleanerService.FormatBytes(chosenBytes)}";

        CleanerListPanel.Children.Clear();
        foreach (var cat in _diskScanSummary.Categories)
        {
            var rowBorder = new Border
            {
                Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
                BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(11)
            };
            var grid = new Grid { ColumnSpacing = 10 };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var cb = new CheckBox { IsChecked = _selectedCleanCats.Contains(cat.Category), MinWidth = 0, VerticalAlignment = VerticalAlignment.Center };
            var capturedCat = cat.Category;
            cb.Checked += (_, _) => { _selectedCleanCats.Add(capturedCat); RenderDiskCleaner(); };
            cb.Unchecked += (_, _) => { _selectedCleanCats.Remove(capturedCat); RenderDiskCleaner(); };
            Grid.SetColumn(cb, 0);
            grid.Children.Add(cb);

            var mid = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            mid.Children.Add(new TextBlock { Text = $"{cat.Title}（{cat.TotalItems} 项）", FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            mid.Children.Add(new TextBlock { Text = cat.Subtitle, FontSize = 10.5, Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"] });
            Grid.SetColumn(mid, 1);
            grid.Children.Add(mid);

            var right = new StackPanel { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            right.Children.Add(new TextBlock { Text = CodexCleanerService.FormatBytes(cat.TotalBytes), FontSize = 12.5, FontWeight = Microsoft.UI.Text.FontWeights.Bold, HorizontalTextAlignment = TextAlignment.Right });
            right.Children.Add(new TextBlock
            {
                Text = cat.ReclaimableBytes > 0 ? $"可释 {CodexCleanerService.FormatBytes(cat.ReclaimableBytes)}" : "无可清项",
                FontSize = 10,
                HorizontalTextAlignment = TextAlignment.Right,
                Foreground = new SolidColorBrush(cat.ReclaimableBytes > 0 ? Color.FromArgb(255, 22, 163, 74) : Colors.Gray)
            });
            Grid.SetColumn(right, 2);
            grid.Children.Add(right);

            rowBorder.Child = grid;
            CleanerListPanel.Children.Add(rowBorder);
        }
    }

    private async void OnCleanSelectedClicked(object sender, RoutedEventArgs e)
    {
        if (_diskScanSummary is null) return;
        var targets = _diskScanSummary.Categories.Where(c => _selectedCleanCats.Contains(c.Category) && c.ReclaimableBytes > 0).ToList();
        if (targets.Count == 0) return;
        var total = targets.Sum(t => t.ReclaimableBytes);
        var dialog = new ContentDialog
        {
            Title = $"确认释放 {CodexCleanerService.FormatBytes(total)} 磁盘空间？",
            Content = $"将安全清理：{string.Join("、", targets.Select(t => t.Title))}\n\nauth.json、config.toml、AGENTS.md、skills 与活跃会话均受保护不会被删除。",
            PrimaryButtonText = "确认清理",
            CloseButtonText = "取消"
        };
        if (await ShowDialogSafeAsync(dialog) != ContentDialogResult.Primary) return;

        var res = await Task.Run(() => CodexCleanerService.Clean(targets));
        CleanerStatusText.Text = $"已释放 {CodexCleanerService.FormatBytes(res.FreedBytes)}（清理 {res.RemovedItems} 项）";
        await ScanDiskAsync();
    }

    // MARK: - Config Center

    private void OnReloadConfigClicked(object sender, RoutedEventArgs e) => LoadConfigCenterUI();

    private void LoadConfigCenterUI()
    {
        _configSnapshot = CodexConfigService.LoadSnapshot();
        ConfigModelBox.Text = _configSnapshot.Model;
        ConfigEffortCombo.Items.Clear();
        int selIdx = 2;
        for (int i = 0; i < CodexConfigService.ReasoningEffortOptions.Length; i++)
        {
            var opt = CodexConfigService.ReasoningEffortOptions[i];
            ConfigEffortCombo.Items.Add(opt.Value);
            if (string.Equals(opt.Value, _configSnapshot.ReasoningEffort, StringComparison.OrdinalIgnoreCase)) selIdx = i;
        }
        ConfigEffortCombo.SelectedIndex = selIdx;
        ConfigAgentsBox.Text = _configSnapshot.AgentsContent;

        ConfigMcpTitle.Text = $"MCP 服务器管理（已启用 {_configSnapshot.McpServers.Count(m => m.Enabled)} / {_configSnapshot.McpServers.Count}）";
        ConfigMcpListPanel.Children.Clear();
        foreach (var srv in _configSnapshot.McpServers)
        {
            var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(4, 2, 4, 2) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var left = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            left.Children.Add(new TextBlock { Text = $"{srv.Name}  [{srv.Transport}]", FontSize = 11.5, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            left.Children.Add(new TextBlock { Text = srv.Target, FontSize = 10, Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"], TextTrimming = TextTrimming.CharacterEllipsis });
            Grid.SetColumn(left, 0);
            row.Children.Add(left);

            var sw = new ToggleSwitch { IsOn = srv.Enabled, OnContent = "", OffContent = "", MinWidth = 0 };
            var capturedName = srv.Name;
            sw.Toggled += (_, _) =>
            {
                CodexConfigService.SetMcpEnabled(capturedName, sw.IsOn);
                ConfigStatusText.Text = $"已{(sw.IsOn ? "启用" : "停用")} MCP「{capturedName}」（已自动备份 config.toml.codexdeck.bak）";
            };
            Grid.SetColumn(sw, 1);
            row.Children.Add(sw);
            ConfigMcpListPanel.Children.Add(row);
        }
        if (_configSnapshot.McpServers.Count == 0)
            ConfigMcpListPanel.Children.Add(new TextBlock { Text = "未检测到 [mcp_servers.*] 配置项", FontSize = 11, Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"] });
    }

    private void OnSaveCoreModelClicked(object sender, RoutedEventArgs e)
    {
        var model = ConfigModelBox.Text?.Trim();
        var eff = ConfigEffortCombo.SelectedItem as string;
        CodexConfigService.UpdateCoreModelSettings(model, eff);
        ConfigStatusText.Text = $"已保存默认模型「{model}」与思考深度「{eff}」（自动备份已更新）";
    }

    private void OnAppendAgentsZhClicked(object sender, RoutedEventArgs e) =>
        ConfigAgentsBox.Text += CodexConfigService.AgentsPresets[0].Snippet;

    private void OnAppendAgentsVerifyClicked(object sender, RoutedEventArgs e) =>
        ConfigAgentsBox.Text += CodexConfigService.AgentsPresets[1].Snippet;

    private void OnSaveAgentsClicked(object sender, RoutedEventArgs e)
    {
        CodexConfigService.SaveAgentsMarkdown(ConfigAgentsBox.Text ?? "");
        ConfigStatusText.Text = "已保存全局 AGENTS.md（自动备份 AGENTS.md.codexdeck.bak 已更新）";
    }

    // MARK: - Health Check

    private void OnRunHealthCheckClicked(object sender, RoutedEventArgs e) => _ = RunHealthCheckAsync();

    private async Task RunHealthCheckAsync()
    {
        HealthOverallText.Text = "正在执行 1 秒系统体检…";
        bool desync = IsDesktopAuthDesynced;
        var liveName = EffectiveActiveAccount?.DisplayName;
        var authName = _accounts.FirstOrDefault(a => a.Active)?.DisplayName;
        int reloginCnt = _accounts.Count(a => a.NeedsRelogin);
        bool cliOk = _cliInfo.IsInstalled;

        _healthReport = await Task.Run(() => CodexHealthService.RunDiagnostics(
            desync, liveName, authName, null, reloginCnt, cliOk));

        HealthScoreText.Text = $"{_healthReport.Score}";
        HealthOverallText.Text = _healthReport.OverallStatusText;
        HealthStatusText.Text = $"体检时间 {AppFormat.Time(_healthReport.CheckedAt)} · 共检查 {_healthReport.Items.Count} 项";

        HealthItemsPanel.Children.Clear();
        foreach (var item in _healthReport.Items)
        {
            var card = new Border
            {
                Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
                BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(12)
            };
            var grid = new Grid { ColumnSpacing = 10 };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var st = new StackPanel { Spacing = 2 };
            var prefix = item.Severity == HealthSeverity.Ok ? "✅ " : (item.Severity == HealthSeverity.Warning ? "⚠️ " : "❌ ");
            st.Children.Add(new TextBlock { Text = prefix + item.Title, FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            st.Children.Add(new TextBlock { Text = item.Detail, FontSize = 10.5, TextWrapping = TextWrapping.Wrap, Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"] });
            Grid.SetColumn(st, 0);
            grid.Children.Add(st);

            if (!string.IsNullOrEmpty(item.FixLabel))
            {
                var btn = new Button { Content = item.FixLabel, VerticalAlignment = VerticalAlignment.Center, Padding = new Thickness(10, 4, 10, 4), FontSize = 11 };
                var captured = item;
                btn.Click += async (_, _) => await ApplyHealthFixAsync(captured);
                Grid.SetColumn(btn, 1);
                grid.Children.Add(btn);
            }
            card.Child = grid;
            HealthItemsPanel.Children.Add(card);
        }
    }

    private async Task ApplyHealthFixAsync(HealthCheckItem item)
    {
        switch (item.FixKind)
        {
            case HealthFixKind.JumpToCleaner:
                OnNavCleanerClicked(this, new RoutedEventArgs());
                return;
            case HealthFixKind.JumpToAccounts:
                OnNavPoolClicked(this, new RoutedEventArgs());
                return;
            case HealthFixKind.SyncDesktopAuth:
                if (EffectiveActiveAccount is AccountInfo live)
                {
                    await CodexService.SwitchAccountAsync(live.SwitchKey);
                    await LoadAccountsAsync(refreshApi: false);
                }
                break;
            case HealthFixKind.KillOrphanProcesses when item.FixPids is not null:
                await Task.Run(() => CodexHealthService.TerminateOrphanProcesses(item.FixPids));
                break;
            case HealthFixKind.CleanStaleLocks when item.FixPaths is not null:
            case HealthFixKind.CleanStaleWorktrees when item.FixPaths is not null:
                await Task.Run(() => CodexHealthService.RemoveSafePaths(item.FixPaths));
                break;
        }
        await RunHealthCheckAsync();
    }

    // MARK: - Skin Center & Official GPT Codex Desktop Skin Store

    private List<CodexThemePack> _installedCodexPacks = new();
    private List<CodexThemePack> _storeCodexPacks = CodexThemeService.BundledStorePacks.ToList();
    private CurrentCodexDesktopTheme _currentCodexTheme = CodexThemeService.ReadCurrentDesktopTheme();

    private void OnRefreshSkinStoreClicked(object sender, RoutedEventArgs e) => _ = RefreshSkinStoreAsync();

    private async Task RefreshSkinStoreAsync()
    {
        SkinCenterStatusText.Text = "正在同步云端 GPT Codex 皮肤商店…";
        var (codexPacks, codexFromCloud) = await CodexThemeService.FetchMergedCatalogAsync();
        _storeCodexPacks = codexPacks;
        _installedCodexPacks = CodexThemeService.LoadInstalledCustomPacks();
        _currentCodexTheme = CodexThemeService.ReadCurrentDesktopTheme(installedPacks: CodexThemeService.BuiltInPacks.Concat(_installedCodexPacks).ToList());

        var (deckSkins, _) = await SkinStoreService.FetchMergedCatalogAsync();
        _storeCatalogSkins = deckSkins;
        _installedCustomSkins = SkinStoreService.LoadInstalledCustomSkins();

        SkinCenterStatusText.Text = codexFromCloud
            ? $"已同步云端 GPT Codex 皮肤商店（{codexPacks.Count} 套免费下载包 · 直接写入官方 config.toml）"
            : $"已加载本地 GPT Codex 皮肤商店（{codexPacks.Count} 套免费皮肤包 · 直接写入官方 config.toml）";
        RenderSkinCenter();
        RefreshWideSidebarSelection();
    }

    private void RenderSkinCenter()
    {
        var allCodexInstalled = CodexThemeService.BuiltInPacks.Concat(_installedCodexPacks).ToList();
        SkinCenterCurrentTitle.Text = $"GPT Codex 皮肤中心 · 当前：{_currentCodexTheme.MatchedPackName ?? _currentCodexTheme.CodeThemeId}";
        SkinInstalledHeader.Text = $"已安装 GPT Codex 官方皮肤（{allCodexInstalled.Count} 套 · 写前自动备份 config.toml）";

        SkinInstalledListPanel.Children.Clear();
        foreach (var pack in allCodexInstalled)
            SkinInstalledListPanel.Children.Add(BuildCodexPackRow(pack, isStoreSection: false));

        SkinStoreListPanel.Children.Clear();
        foreach (var pack in _storeCodexPacks)
            SkinStoreListPanel.Children.Add(BuildCodexPackRow(pack, isStoreSection: true));
    }

    private UIElement BuildCodexPackRow(CodexThemePack pack, bool isStoreSection)
    {
        bool isApplied = string.Equals(_currentCodexTheme.MatchedPackId, pack.Id, StringComparison.OrdinalIgnoreCase);
        bool isInstalled = pack.IsBuiltIn || _installedCodexPacks.Any(x => string.Equals(x.Id, pack.Id, StringComparison.OrdinalIgnoreCase));

        var border = new Border
        {
            Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = isApplied ? new SolidColorBrush(ParseHexColor(pack.Accent)) : (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
            BorderThickness = new Thickness(isApplied ? 1.5 : 1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(11)
        };
        var grid = new Grid { ColumnSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(50) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var swatch = new Border
        {
            Width = 46,
            Height = 32,
            CornerRadius = new CornerRadius(7),
            Background = new SolidColorBrush(ParseHexColor(pack.Surface)),
            BorderBrush = new SolidColorBrush(ParseHexColor(pack.Accent)),
            BorderThickness = new Thickness(2),
            Child = new Border
            {
                Width = 18,
                Height = 6,
                CornerRadius = new CornerRadius(3),
                Background = new SolidColorBrush(ParseHexColor(pack.Accent)),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            }
        };
        Grid.SetColumn(swatch, 0);
        grid.Children.Add(swatch);

        var info = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        var modeTag = pack.IsDark ? "暗黑" : "浅色";
        info.Children.Add(new TextBlock { Text = $"{pack.Name}  ·  {modeTag} · {pack.CodeThemeId}", FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        info.Children.Add(new TextBlock { Text = pack.Subtitle, FontSize = 10.5, Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"] });
        Grid.SetColumn(info, 1);
        grid.Children.Add(info);

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var captured = pack;
        if (isInstalled)
        {
            var applyBtn = new Button { Content = isApplied ? "已应用" : "应用到 Codex", Style = (Style)Application.Current.Resources["AccentButtonStyle"], Padding = new Thickness(10, 4, 10, 4), FontSize = 11 };
            applyBtn.Click += (_, _) =>
            {
                CodexThemeService.ApplyToCodexDesktop(captured);
                _currentCodexTheme = CodexThemeService.ReadCurrentDesktopTheme(installedPacks: CodexThemeService.BuiltInPacks.Concat(_installedCodexPacks).ToList());
                var pkg = new DataPackage();
                pkg.SetText(captured.CodexThemeV1String);
                Clipboard.SetContent(pkg);
                SkinCenterStatusText.Text = $"已写入 Codex 官方配置「{captured.Name}」并复制口令（重启 Codex 或在 Codex 外观→导入粘贴即可生效）";
                RenderSkinCenter();
            };
            actions.Children.Add(applyBtn);
        }
        else
        {
            var dlBtn = new Button { Content = "下载安装", Style = (Style)Application.Current.Resources["AccentButtonStyle"], Padding = new Thickness(10, 4, 10, 4), FontSize = 11 };
            dlBtn.Click += async (_, _) =>
            {
                dlBtn.IsEnabled = false;
                dlBtn.Content = "下载中…";
                var (installedPack, fromCloud) = await CodexThemeService.DownloadAndInstallPackAsync(captured);
                _installedCodexPacks = CodexThemeService.LoadInstalledCustomPacks();
                CodexThemeService.ApplyToCodexDesktop(installedPack);
                _currentCodexTheme = CodexThemeService.ReadCurrentDesktopTheme(installedPacks: CodexThemeService.BuiltInPacks.Concat(_installedCodexPacks).ToList());
                SkinCenterStatusText.Text = fromCloud
                    ? $"已从云端下载并写入 Codex 皮肤「{installedPack.Name}」（重启 Codex 生效）"
                    : $"已安装并写入 Codex 皮肤「{installedPack.Name}」（重启 Codex 生效）";
                RenderSkinCenter();
                RefreshWideSidebarSelection();
            };
            actions.Children.Add(dlBtn);
        }

        var copyCodeBtn = new Button { Content = "口令", Padding = new Thickness(8, 4, 8, 4), FontSize = 11 };
        ToolTipService.SetToolTip(copyCodeBtn, "复制官方 codex-theme-v1 导入口令（在 Codex 设置→外观→导入直接粘贴，零重启生效）");
        copyCodeBtn.Click += (_, _) =>
        {
            var pkg = new DataPackage();
            pkg.SetText(captured.CodexThemeV1String);
            Clipboard.SetContent(pkg);
            SkinCenterStatusText.Text = $"已复制「{captured.Name}」官方主题口令（codex-theme-v1），在 Codex 设置→外观→导入粘贴即可零重启换肤";
        };
        actions.Children.Add(copyCodeBtn);

        if (!isStoreSection && !pack.IsBuiltIn)
        {
            var delBtn = new Button { Content = "卸载", Padding = new Thickness(8, 4, 8, 4), FontSize = 11 };
            delBtn.Click += (_, _) =>
            {
                CodexThemeService.UninstallPack(captured.Id);
                _installedCodexPacks = CodexThemeService.LoadInstalledCustomPacks();
                RenderSkinCenter();
                RefreshWideSidebarSelection();
            };
            actions.Children.Add(delBtn);
        }

        Grid.SetColumn(actions, 2);
        grid.Children.Add(actions);
        border.Child = grid;
        return border;
    }
}
