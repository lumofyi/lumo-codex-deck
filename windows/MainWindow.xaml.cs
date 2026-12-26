using System.Diagnostics;
using System.Windows.Input;
using CodexDeck.Services;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics;
using Windows.UI;

namespace CodexDeck;

internal sealed class SimpleCommand : ICommand
{
    private readonly Action _execute;
    public SimpleCommand(Action execute) => _execute = execute;
    public event EventHandler? CanExecuteChanged { add { } remove { } }
    public bool CanExecute(object? parameter) => true;
    public void Execute(object? parameter) => _execute();
}

public sealed partial class MainWindow : Window
{
    private readonly UserSettings _settings;
    private UsageMode _usageMode;
    private CliInfo _cliInfo;
    private bool _hasLoadedAccountsOnce;
    private bool _suppressToggleEvents;

    private TokenUsageSummary? _tokenSummary;
    private string? _hoveredTokenDayKey;
    private bool _showTokenDetails;

    private TiboStatus? _tiboStatus;
    private string? _tiboTranslatedQuote;
    private List<TiboResetEvent> _tiboHistory = new();
    private bool _showOriginalTibo;

    private PendingUpdateInfo? _pendingUpdate;
    private UpdateManifest.PlatformAsset? _pendingAsset;
    private string? _pendingVersion;
    private string? _pendingNotes;

    public MainWindow()
    {
        InitializeComponent();

        // 严格遵循 Windows 11 Fluent 2 紧凑面板尺寸
        AppWindow.Resize(new SizeInt32(420, 740));
        ExtendsContentIntoTitleBar = true;

        _settings = SettingsStore.Load();
        _usageMode = SettingsStore.ParseMode(_settings.UsageMode);
        _cliInfo = CodexService.DetectCodexCli();

        SettingsVersionText.Text = $"v{UpdateService.CurrentVersion}";
        UpdateStatusText.Text = $"当前版本 v{UpdateService.CurrentVersion}";

        _suppressToggleEvents = true;
        StartupToggle.IsOn = SettingsStore.IsLaunchAtStartupEnabled();
        AutoUpdateToggle.IsOn = _settings.AutoCheckUpdates;
        _suppressToggleEvents = false;

        TrayIcon.LeftClickCommand = new SimpleCommand(ToggleWindowVisibility);

        ApplyModeUI();
        RefreshCliUI();

        _ = LoadAccountsAsync(refreshApi: false);
        _ = LoadTokenStatsAsync();
        _ = LoadTiboAsync();
        if (_settings.AutoCheckUpdates)
            _ = CheckUpdatesAsync(userInitiated: false);
    }

    private void ToggleWindowVisibility()
    {
        Activate();
    }

    private void OnTrayShowClicked(object sender, RoutedEventArgs e) => Activate();

    private void OnQuitClicked(object sender, RoutedEventArgs e)
    {
        TrayIcon.Dispose();
        Application.Current.Exit();
    }

    private void OnOpenSettingsClicked(object sender, RoutedEventArgs e)
    {
        _cliInfo = CodexService.DetectCodexCli();
        RefreshCliUI();
        MainView.Visibility = Visibility.Collapsed;
        SettingsView.Visibility = Visibility.Visible;
    }

    private void OnCloseSettingsClicked(object sender, RoutedEventArgs e)
    {
        SettingsView.Visibility = Visibility.Collapsed;
        MainView.Visibility = Visibility.Visible;
    }

    private void OnAddAccountClicked(object sender, RoutedEventArgs e)
    {
        CodexService.OpenDeviceLoginInTerminal();
        ShowBanner("已在终端打开官方设备码登录，完成后点击「刷新额度」即可看到新账号。");
    }

    private void OnDesktopModeClicked(object sender, RoutedEventArgs e) => SetMode(UsageMode.Desktop);
    private void OnCliModeClicked(object sender, RoutedEventArgs e) => SetMode(UsageMode.Cli);

    private void SetMode(UsageMode mode)
    {
        if (_usageMode == mode) return;
        _usageMode = mode;
        _settings.UsageMode = mode == UsageMode.Cli ? "cli" : "desktop";
        SettingsStore.Save(_settings);
        _cliInfo = CodexService.DetectCodexCli();
        ApplyModeUI();
        RefreshCliUI();
        BannerBorder.Visibility = Visibility.Collapsed;
    }

    private void ApplyModeUI()
    {
        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        DesktopModeButton.Style = _usageMode == UsageMode.Desktop ? accentStyle : null;
        CliModeButton.Style = _usageMode == UsageMode.Cli ? accentStyle : null;

        if (_usageMode == UsageMode.Desktop)
        {
            PrimaryLaunchButton.Content = "打开桌面端";
            ToolTipService.SetToolTip(PrimaryLaunchButton, "启动或激活 ChatGPT / Codex 桌面端");
        }
        else
        {
            PrimaryLaunchButton.Content = _cliInfo.IsInstalled ? "启动 CLI 终端" : "安装 CLI";
            ToolTipService.SetToolTip(PrimaryLaunchButton, _cliInfo.IsInstalled
                ? $"打开终端并进入 {(_cliInfo.HasCodext ? "codext" : "codex")}"
                : "本机未检测到 Codex CLI，点击查看安装指引");
        }
    }

    private void RefreshCliUI()
    {
        SettingsCliStatusText.Text = _cliInfo.StatusSummary;
        SettingsCliButton.Content = _cliInfo.IsInstalled ? "打开终端" : "安装指引";
        CliModeButton.Content = _cliInfo.IsInstalled ? "CLI 模式" : "CLI 模式 (未装)";
    }

    private async void OnPrimaryLaunchClicked(object sender, RoutedEventArgs e)
    {
        if (_usageMode == UsageMode.Desktop)
        {
            if (!CodexService.OpenDesktopApp())
                ShowBanner("未检测到本地 ChatGPT / Codex 桌面端，请手动打开。");
            return;
        }
        await OpenOrPromptCliAsync();
    }

    private async void OnSettingsCliClicked(object sender, RoutedEventArgs e) => await OpenOrPromptCliAsync();

    private async Task OpenOrPromptCliAsync()
    {
        _cliInfo = CodexService.DetectCodexCli();
        RefreshCliUI();
        ApplyModeUI();

        if (_cliInfo.IsInstalled)
        {
            CodexService.OpenTerminalWithCli(preferCodext: true);
            return;
        }

        const string installCmd = "npm install -g @loongphy/codext";
        var dialog = new ContentDialog
        {
            Title = "未检测到 Codex CLI",
            Content = $"当前未在本机找到 codex 或 codext。\n\n推荐安装支持免重启热切号的 codext：\n{installCmd}\n\n（如需官方原版：npm install -g @openai/codex）",
            PrimaryButtonText = "复制安装命令",
            CloseButtonText = "取消",
            XamlRoot = Content.XamlRoot
        };
        var result = await dialog.ShowAsync();
        if (result == ContentDialogResult.Primary)
        {
            var pkg = new DataPackage();
            pkg.SetText(installCmd);
            Clipboard.SetContent(pkg);
            ShowBanner($"已复制安装命令：{installCmd}");
        }
    }

    private async void OnRefreshClicked(object sender, RoutedEventArgs e)
    {
        await Task.WhenAll(
            LoadAccountsAsync(refreshApi: true),
            LoadTokenStatsAsync(),
            LoadTiboAsync()
        );
    }

    // MARK: - Accounts

    private async Task LoadAccountsAsync(bool refreshApi, AccountInfo? target = null)
    {
        if (!RefreshButton.IsEnabled) return;
        RefreshButton.IsEnabled = false;
        AccountsPanel.IsHitTestVisible = false;
        StatusText.Text = target is null
            ? (refreshApi ? "正在刷新额度…" : "正在读取本地账号…")
            : $"正在切换到 {target.DisplayName}…";

        try
        {
            if (target is not null)
                await CodexService.SwitchAccountAsync(target.SwitchKey);

            var accounts = await CodexService.FetchAccountsAsync(refreshApi);
            _hasLoadedAccountsOnce = true;
            RenderAccounts(accounts);

            if (target is null)
            {
                StatusText.Text = $"更新于 {AppFormat.Time(DateTimeOffset.Now)} · {accounts.Count} 个账号";
            }
            else if (target.IsVerifiedActive(accounts))
            {
                StatusText.Text = $"更新于 {AppFormat.Time(DateTimeOffset.Now)}";
                ShowBanner(_usageMode == UsageMode.Cli
                    ? (_cliInfo.HasCodext
                        ? $"已切到 {target.DisplayName}（CLI 已同步，codext 直接生效）"
                        : $"已切到 {target.DisplayName}（CLI 已同步，新开终端会话生效）")
                    : $"已切换到 {target.DisplayName}，请重启已打开的 ChatGPT 桌面端生效");
            }
            else
            {
                ShowBanner("未能确认目标账号，请刷新核对。");
            }
        }
        catch (Exception ex)
        {
            _hasLoadedAccountsOnce = true;
            StatusText.Text = target is null ? "读取失败" : "切换未确认";
            ShowBanner(AppFormat.ShortMessage(ex.Message));
        }
        finally
        {
            RefreshButton.IsEnabled = true;
            AccountsPanel.IsHitTestVisible = true;
        }
    }

    private void RenderAccounts(List<AccountInfo> accounts)
    {
        AccountsPanel.Children.Clear();
        if (accounts.Count == 0 && _hasLoadedAccountsOnce)
        {
            var emptyCard = new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(16),
                BorderThickness = new Thickness(1),
                Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
                BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"]
            };
            var stack = new StackPanel { Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center };
            stack.Children.Add(new TextBlock
            {
                Text = "尚未绑定任何账号",
                Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
                HorizontalAlignment = HorizontalAlignment.Center
            });
            stack.Children.Add(new TextBlock
            {
                Text = "通过官方设备码登录即可切换账号与监控额度",
                Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
                Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
                HorizontalAlignment = HorizontalAlignment.Center
            });
            var btn = new Button
            {
                Content = "绑定第一个账号",
                Style = (Style)Application.Current.Resources["AccentButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Center
            };
            btn.Click += OnAddAccountClicked;
            stack.Children.Add(btn);
            emptyCard.Child = stack;
            AccountsPanel.Children.Add(emptyCard);
            return;
        }

        foreach (var acc in accounts)
            AccountsPanel.Children.Add(BuildAccountCard(acc));
    }

    private UIElement BuildAccountCard(AccountInfo acc)
    {
        var border = new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(12),
            BorderThickness = new Thickness(1),
            Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = acc.NeedsRelogin
                ? new SolidColorBrush(Colors.IndianRed)
                : (Brush)Application.Current.Resources[acc.Active ? "AccentFillColorDefaultBrush" : "CardStrokeColorDefaultBrush"]
        };

        var root = new StackPanel { Spacing = 8 };

        // Top row
        var header = new Grid { ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var infoStack = new StackPanel { Spacing = 2 };
        infoStack.Children.Add(new TextBlock
        {
            Text = $"{acc.DisplayName}  ·  {acc.PlanDisplay}",
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"]
        });
        infoStack.Children.Add(new TextBlock
        {
            Text = acc.Email,
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
            TextTrimming = TextTrimming.CharacterEllipsis
        });
        if (acc.NeedsRelogin)
        {
            infoStack.Children.Add(new TextBlock
            {
                Text = $"⚠ {acc.AuthIssue ?? "登录已失效"} · 请重新登录",
                Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
                Foreground = new SolidColorBrush(Colors.IndianRed)
            });
        }
        Grid.SetColumn(infoStack, 0);
        header.Children.Add(infoStack);

        if (acc.NeedsRelogin)
        {
            var reloginBtn = new Button { Content = "重新登录", Padding = new Thickness(10, 4, 10, 4) };
            reloginBtn.Click += OnAddAccountClicked;
            Grid.SetColumn(reloginBtn, 1);
            header.Children.Add(reloginBtn);
        }
        else if (acc.Active)
        {
            var badge = new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(8, 3, 8, 3),
                VerticalAlignment = VerticalAlignment.Center,
                Background = new SolidColorBrush(Color.FromArgb(32, 34, 197, 94)),
                Child = new TextBlock
                {
                    Text = _usageMode == UsageMode.Cli ? "● CLI 当前" : "● 当前",
                    FontSize = 11,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = new SolidColorBrush(Color.FromArgb(255, 22, 163, 74))
                }
            };
            Grid.SetColumn(badge, 1);
            header.Children.Add(badge);
        }
        else
        {
            var switchBtn = new Button { Content = "切换", Padding = new Thickness(12, 4, 12, 4) };
            switchBtn.Click += async (_, _) => await LoadAccountsAsync(refreshApi: false, target: acc);
            Grid.SetColumn(switchBtn, 1);
            header.Children.Add(switchBtn);
        }

        root.Children.Add(header);

        // Usage bars (5 小时 & 周额度)
        var bars = new StackPanel { Spacing = 5 };
        if (acc.HasFiveHourWindow || !acc.HasWeeklyWindow)
            bars.Children.Add(BuildUsageRow("5 小时", acc.FiveHourRemaining, acc.FiveHourResetsAt, acc.Active));
        if (acc.HasWeeklyWindow)
            bars.Children.Add(BuildUsageRow("周额度", acc.WeeklyRemaining, acc.WeeklyResetsAt, acc.Active));
        root.Children.Add(bars);

        border.Child = root;
        return border;
    }

    private UIElement BuildUsageRow(string label, int? remaining, double? resetsAt, bool isActive)
    {
        var grid = new Grid { ColumnSpacing = 8 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(42) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(36) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var labelText = new TextBlock
        {
            Text = label,
            FontSize = 11,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"]
        };
        Grid.SetColumn(labelText, 0);
        grid.Children.Add(labelText);

        var barColor = remaining switch
        {
            <= 10 => new SolidColorBrush(Colors.IndianRed),
            <= 25 => new SolidColorBrush(Colors.DarkOrange),
            _ => isActive
                ? new SolidColorBrush(Color.FromArgb(255, 22, 163, 74))
                : (Brush)Application.Current.Resources["AccentFillColorDefaultBrush"]
        };

        var bar = new ProgressBar
        {
            Minimum = 0,
            Maximum = 100,
            Value = remaining ?? 0,
            Height = 5,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = barColor
        };
        Grid.SetColumn(bar, 1);
        grid.Children.Add(bar);

        var pctText = new TextBlock
        {
            Text = remaining is int v ? $"{v}%" : "--",
            FontSize = 11,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            HorizontalTextAlignment = TextAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = remaining is null
                ? (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"]
                : barColor
        };
        Grid.SetColumn(pctText, 2);
        grid.Children.Add(pctText);

        var resetStr = remaining is null ? "—" : (AppFormat.ResetText(resetsAt) ?? "—");
        var resetText = new TextBlock
        {
            Text = resetStr,
            FontSize = 10.5,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = (Brush)Application.Current.Resources["TextFillColorTertiaryBrush"]
        };
        Grid.SetColumn(resetText, 3);
        grid.Children.Add(resetText);

        return grid;
    }

    // MARK: - Token stats card

    private async Task LoadTokenStatsAsync()
    {
        var summary = await Task.Run(() => TokenStatsService.LoadSummary(dayCount: 7));
        _tokenSummary = summary;
        RenderTokenStats();
    }

    private void OnToggle7dClicked(object sender, RoutedEventArgs e)
    {
        _showTokenDetails = !_showTokenDetails;
        Toggle7dButton.Content = _showTokenDetails ? "收起 ⌃" : "近 7 天 ⌄";
        TokenDetailsPanel.Visibility = _showTokenDetails ? Visibility.Visible : Visibility.Collapsed;
    }

    private void RenderTokenStats()
    {
        if (_tokenSummary is null) return;
        var summary = _tokenSummary;
        var today = summary.Today;
        var active = _hoveredTokenDayKey is not null
            ? summary.Days.FirstOrDefault(d => d.DayKey == _hoveredTokenDayKey) ?? today
            : today;
        var isOther = active.DayKey != today.DayKey;

        if (!isOther)
        {
            TokenHeaderText.Text = "今日用量";
        }
        else
        {
            var lbl = TokenStatsService.ShortDayLabel(active.DayKey);
            var mmdd = active.DayKey.Length >= 5 ? active.DayKey[5..] : active.DayKey;
            TokenHeaderText.Text = lbl == "昨天" ? $"昨日用量 · {mmdd}" : $"{lbl} 用量";
        }

        if (active.CacheHitRate is int hit && active.InputTokens > 0)
        {
            CacheRateText.Text = $"缓存 {hit}%";
            CacheRateBadge.Visibility = Visibility.Visible;
        }
        else
        {
            CacheRateBadge.Visibility = Visibility.Collapsed;
        }

        TokenCountText.Text = TokenStatsService.FormatTokens(active.TotalTokens);
        TokenUsdText.Text = $"≈ {TokenStatsService.FormatUsd(active.EstimatedCostUsd)}";
        TokenCnyText.Text = $"({TokenStatsService.FormatCny(active.EstimatedCostUsd)})";

        // 7-day interactive bar chart (square-root scaling)
        TokenBarChartGrid.Children.Clear();
        TokenBarChartGrid.ColumnDefinitions.Clear();
        var chrono = summary.Days.AsEnumerable().Reverse().ToList();
        var maxTok = Math.Max(1L, summary.MaxDailyTokens);
        var accentBrush = (Brush)Application.Current.Resources["AccentFillColorDefaultBrush"];
        var mutedBrush = (Brush)Application.Current.Resources["ControlStrongFillColorDefaultBrush"];

        for (int i = 0; i < chrono.Count; i++)
        {
            var day = chrono[i];
            TokenBarChartGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var isSelected = day.DayKey == active.DayKey;
            var ratio = (double)day.TotalTokens / maxTok;
            var barH = day.TotalTokens > 0 ? Math.Max(4.5, Math.Sqrt(ratio) * 24.0) : 2.5;

            var col = new StackPanel
            {
                Spacing = 3,
                VerticalAlignment = VerticalAlignment.Bottom,
                Background = new SolidColorBrush(Colors.Transparent)
            };
            col.Children.Add(new Border
            {
                Height = barH,
                CornerRadius = new CornerRadius(2.5),
                Background = isSelected ? accentBrush : mutedBrush,
                Opacity = isSelected ? 1.0 : (day.TotalTokens > 0 ? 0.30 : 0.12)
            });
            col.Children.Add(new TextBlock
            {
                Text = TokenStatsService.ShortDayLabel(day.DayKey),
                FontSize = 9.5,
                HorizontalAlignment = HorizontalAlignment.Center,
                FontWeight = isSelected ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
                Foreground = (Brush)Application.Current.Resources[isSelected ? "TextFillColorPrimaryBrush" : "TextFillColorSecondaryBrush"]
            });

            var capturedKey = day.DayKey;
            col.PointerEntered += (_, _) =>
            {
                _hoveredTokenDayKey = capturedKey;
                RenderTokenStats();
            };
            col.PointerExited += (_, _) =>
            {
                if (_hoveredTokenDayKey == capturedKey)
                {
                    _hoveredTokenDayKey = null;
                    RenderTokenStats();
                }
            };

            Grid.SetColumn(col, i);
            TokenBarChartGrid.Children.Add(col);
        }

        // Expandable 7-day details
        TokenDailyRowsPanel.Children.Clear();
        foreach (var day in summary.Days)
        {
            var isToday = day.DayKey == today.DayKey;
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(38) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(52) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(54) });

            var dLbl = new TextBlock
            {
                Text = TokenStatsService.ShortDayLabel(day.DayKey),
                FontSize = 11,
                FontWeight = isToday ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(dLbl, 0);
            row.Children.Add(dLbl);

            var bar = new ProgressBar
            {
                Minimum = 0,
                Maximum = maxTok,
                Value = day.TotalTokens,
                Height = 4,
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(bar, 1);
            row.Children.Add(bar);

            var tLbl = new TextBlock
            {
                Text = TokenStatsService.FormatTokens(day.TotalTokens),
                FontSize = 11,
                HorizontalTextAlignment = TextAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(tLbl, 2);
            row.Children.Add(tLbl);

            var cLbl = new TextBlock
            {
                Text = TokenStatsService.FormatUsd(day.EstimatedCostUsd),
                FontSize = 11,
                HorizontalTextAlignment = TextAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = isToday ? accentBrush : (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"]
            };
            Grid.SetColumn(cLbl, 3);
            row.Children.Add(cLbl);

            TokenDailyRowsPanel.Children.Add(row);
        }

        Token7dTotalText.Text =
            $"{TokenStatsService.FormatTokens(summary.Total7dTokens)} Tokens · ≈ {TokenStatsService.FormatUsd(summary.Total7dCostUsd)} ({TokenStatsService.FormatCny(summary.Total7dCostUsd)})";
    }

    // MARK: - Tibo reset tracker

    private async Task LoadTiboAsync()
    {
        try
        {
            var result = await TiboService.FetchAllAsync();
            _tiboStatus = result.Status;
            _tiboHistory = result.History;
            _showOriginalTibo = false;

            var rawQuote = TiboService.ActiveQuote(result.Status);
            _tiboTranslatedQuote = string.IsNullOrEmpty(rawQuote)
                ? null
                : TiboService.FallbackChineseSummary(result.Status, rawQuote);
            RenderTibo();

            if (!string.IsNullOrEmpty(rawQuote) && !TiboService.ContainsMostlyChinese(rawQuote))
            {
                var translated = await TiboService.TranslateToChineseAsync(rawQuote);
                if (!string.IsNullOrEmpty(translated) && _tiboStatus == result.Status)
                {
                    _tiboTranslatedQuote = translated;
                    RenderTibo();
                }
            }
        }
        catch (Exception ex)
        {
            TiboQuoteText.Text = $"Tibo 重置预告获取失败：{AppFormat.ShortMessage(ex.Message)}";
            TiboQuoteActions.Visibility = Visibility.Collapsed;
        }
    }

    private void OnToggleTiboLangClicked(object sender, RoutedEventArgs e)
    {
        _showOriginalTibo = !_showOriginalTibo;
        RenderTibo();
    }

    private void OnOpenTiboSourceClicked(object sender, RoutedEventArgs e)
    {
        if (_tiboStatus is null) return;
        var url = TiboService.ActiveQuoteUrl(_tiboStatus);
        if (!string.IsNullOrWhiteSpace(url)) OpenUrl(url);
    }

    private void RenderTibo()
    {
        if (_tiboStatus is null) return;
        var s = _tiboStatus;
        TiboProb24Text.Text = s.Probability24 is int p24 ? $"24H {p24}%" : "24H --";
        TiboProb48Text.Text = s.Probability48 is int p48 ? $"48H {p48}%" : "48H --";

        var rawQuote = TiboService.ActiveQuote(s);
        var hasTranslatable = !string.IsNullOrEmpty(rawQuote) && !TiboService.ContainsMostlyChinese(rawQuote);

        if (s.IsPromised)
        {
            TiboQuoteText.Text = string.IsNullOrEmpty(rawQuote)
                ? "已预告下一次全员重置，请留意到账时间"
                : (_showOriginalTibo ? rawQuote : (_tiboTranslatedQuote ?? TiboService.FallbackChineseSummary(s, rawQuote)));
        }
        else if (s.TeaseActive)
        {
            TiboQuoteText.Text = string.IsNullOrEmpty(rawQuote)
                ? "出现疑似重置信号"
                : (_showOriginalTibo ? rawQuote : (_tiboTranslatedQuote ?? TiboService.FallbackChineseSummary(s, rawQuote)));
        }
        else if (s.Answer == "yes")
        {
            TiboQuoteText.Text = "今日已完成全员重置，符合条件的账号额度已回满";
        }
        else
        {
            TiboQuoteText.Text = "暂未发布新的全员重置预告";
        }

        TiboQuoteActions.Visibility = hasTranslatable ? Visibility.Visible : Visibility.Collapsed;
        ToggleTiboLangButton.Content = _showOriginalTibo ? "显示中文" : "显示原文";
        TiboSourceLink.Visibility = !string.IsNullOrWhiteSpace(TiboService.ActiveQuoteUrl(s))
            ? Visibility.Visible : Visibility.Collapsed;

        var deadline = s.WindowTargetAt ?? s.WindowEnd;
        if (deadline is DateTimeOffset dl)
        {
            TiboDeadlineText.Text = $"⏱ 预计 {AppFormat.ShortResetDate(dl.ToUnixTimeSeconds())} 前 · {TiboService.DeadlineDescription(dl)}";
            TiboDeadlineText.Visibility = Visibility.Visible;
        }
        else
        {
            TiboDeadlineText.Visibility = Visibility.Collapsed;
        }

        TiboHistoryPanel.Children.Clear();
        if (_tiboHistory.Count > 0)
        {
            TiboHistoryPanel.Children.Add(new Border
            {
                Height = 1,
                Background = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"]
            });
            foreach (var ev in _tiboHistory.Take(2))
            {
                var btn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(4, 3, 4, 3),
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0)
                };
                var row = new Grid();
                row.Children.Add(new TextBlock
                {
                    Text = $"● {AppFormat.LongDateTime(ev.Date)}  全员回满",
                    FontSize = 11,
                    VerticalAlignment = VerticalAlignment.Center
                });
                row.Children.Add(new TextBlock
                {
                    Text = $"{AppFormat.RelativeAge(ev.Date)} ↗",
                    FontSize = 10.5,
                    HorizontalAlignment = HorizontalAlignment.Right,
                    VerticalAlignment = VerticalAlignment.Center,
                    Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"]
                });
                btn.Content = row;
                if (!string.IsNullOrWhiteSpace(ev.UrlString))
                {
                    var targetUrl = ev.UrlString;
                    btn.Click += (_, _) => OpenUrl(targetUrl);
                }
                TiboHistoryPanel.Children.Add(btn);
            }
        }
    }

    // MARK: - Settings & Auto-update

    private void OnStartupToggled(object sender, RoutedEventArgs e)
    {
        if (_suppressToggleEvents) return;
        var actual = SettingsStore.SetLaunchAtStartup(StartupToggle.IsOn);
        _suppressToggleEvents = true;
        StartupToggle.IsOn = actual;
        _suppressToggleEvents = false;
    }

    private void OnAutoUpdateToggled(object sender, RoutedEventArgs e)
    {
        if (_suppressToggleEvents) return;
        _settings.AutoCheckUpdates = AutoUpdateToggle.IsOn;
        SettingsStore.Save(_settings);
        if (_settings.AutoCheckUpdates)
            _ = CheckUpdatesAsync(userInitiated: false);
    }

    private async void OnCheckUpdateClicked(object sender, RoutedEventArgs e)
    {
        if (!CheckUpdateButton.IsEnabled) return;
        CheckUpdateButton.IsEnabled = false;
        try
        {
            if (_pendingUpdate is not null)
            {
                ApplyReadyUpdate(_pendingUpdate);
                return;
            }
            if (_pendingAsset is not null && _pendingVersion is not null)
            {
                await StageAndShowUpdateAsync(_pendingVersion, _pendingAsset, _pendingNotes, applyImmediately: true);
                return;
            }
            await CheckUpdatesAsync(userInitiated: true);
        }
        finally
        {
            CheckUpdateButton.IsEnabled = true;
        }
    }

    private void OnDismissUpdateClicked(object sender, RoutedEventArgs e) =>
        BottomUpdateCard.Visibility = Visibility.Collapsed;

    private void OnApplyReadyUpdateClicked(object sender, RoutedEventArgs e)
    {
        if (_pendingUpdate is not null) ApplyReadyUpdate(_pendingUpdate);
    }

    private async Task CheckUpdatesAsync(bool userInitiated)
    {
        try
        {
            if (userInitiated) UpdateStatusText.Text = "正在检查更新…";
            var (available, manifest, asset, configured) = await UpdateService.CheckAsync();
            if (!configured)
            {
                if (userInitiated) UpdateStatusText.Text = "暂未配置更新源";
                return;
            }
            if (available && manifest is not null && asset is not null)
            {
                _pendingAsset = asset;
                _pendingVersion = manifest.Version;
                _pendingNotes = manifest.ReleaseNotes;
                await StageAndShowUpdateAsync(manifest.Version, asset, manifest.ReleaseNotes, applyImmediately: false);
            }
            else if (userInitiated)
            {
                UpdateStatusText.Text = $"已是最新版 v{UpdateService.CurrentVersion}";
            }
        }
        catch (Exception ex)
        {
            if (userInitiated) UpdateStatusText.Text = $"检查失败：{AppFormat.ShortMessage(ex.Message)}";
        }
    }

    private async Task StageAndShowUpdateAsync(string version, UpdateManifest.PlatformAsset asset, string? notes, bool applyImmediately)
    {
        UpdateStatusText.Text = $"正在后台下载并校验 v{version}…";
        try
        {
            var info = await UpdateService.StageUpdateAsync(version, asset, notes);
            _pendingUpdate = info;
            UpdateStatusText.Text = $"v{info.Version} 已下载就绪，重启即更新";
            CheckUpdateButton.Content = "重启更新";

            BottomUpdateTitle.Text = $"发现新版本 v{info.Version}";
            BottomUpdateNotes.Text = string.IsNullOrWhiteSpace(info.ReleaseNotes)
                ? "更新包已在后台校验完成，点击立即更新或下次打开时自动升级。"
                : info.ReleaseNotes.Trim();
            BottomUpdateCard.Visibility = Visibility.Visible;

            if (applyImmediately)
                ApplyReadyUpdate(info);
        }
        catch (Exception ex)
        {
            UpdateStatusText.Text = $"下载失败：{AppFormat.ShortMessage(ex.Message)}";
        }
    }

    private void ApplyReadyUpdate(PendingUpdateInfo info)
    {
        try
        {
            UpdateService.ApplyPendingUpdate(info);
            TrayIcon.Dispose();
            Application.Current.Exit();
        }
        catch (Exception ex)
        {
            UpdateStatusText.Text = $"更新失败：{AppFormat.ShortMessage(ex.Message)}";
            ShowBanner($"更新失败：{AppFormat.ShortMessage(ex.Message)}");
        }
    }

    private void ShowBanner(string text)
    {
        BannerText.Text = text;
        BannerBorder.Visibility = Visibility.Visible;
    }

    private static void OpenUrl(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
        catch { }
    }
}
