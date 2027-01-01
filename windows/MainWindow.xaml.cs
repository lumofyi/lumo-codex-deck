using System.Diagnostics;
using System.Windows.Input;
using CodexDeck.Services;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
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
    private string _tokenRange = "today"; // today | week | month
    private string _insightsTab = "usage"; // usage | quota
    private AccountInfo? _recommendedAccount;
    private List<AccountInfo> _accounts = new();
    private string? _liveDesktopAccountKey;
    private bool _isWakingUp;
    private bool _isWideMode;
    private string _wideNavTab = "workbench"; // workbench | pool | analytics | settings
    private string _analyticsRange = "month"; // today | week | month
    private int _analyticsDailyWindow = 30;
    private SkinPackage _activeSkin = SkinStoreService.BuiltInSkins[0];
    private List<SkinPackage> _installedCustomSkins = new();
    private List<SkinPackage> _storeCatalogSkins = SkinStoreService.BundledStoreCatalog.ToList();
    private AppAppearanceMode _appearanceMode = AppAppearanceMode.System;
    private string _accountSearch = "";
    private string _accountFilter = "all"; // all | avail | exhausted
    private string _accountSort = "reset"; // reset | number | quota
    private readonly DispatcherTimer _wakeUpTimer = new();
    private readonly DispatcherTimer _localWatchTimer = new();
    private string? _lastHandledExhaustionKey;
    private readonly SeamlessSwitchEngine _seamlessEngine = new();

    private List<QuotaSamplePoint> _quotaSamples = new();
    private QuotaTrendRange _quotaRange = QuotaTrendRange.Hours24;
    private QuotaWindowMetric _quotaMetric = QuotaWindowMetric.Weekly;
    private QuotaTrendSeries? _currentQuotaSeries;
    private QuotaChartPoint? _hoveredQuotaPoint;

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

        RootGrid.ActualThemeChanged += (_, _) => RefreshDeckBrushes();
        ExtendsContentIntoTitleBar = true;

        try
        {
            var icoPath = System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
            if (System.IO.File.Exists(icoPath))
            {
                AppWindow.SetIcon(icoPath);
                TrayIcon.IconSource = new BitmapImage(new Uri(icoPath));
            }
            var pngPath = System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.png");
            if (System.IO.File.Exists(pngPath))
            {
                BrandHeaderIcon.Source = new BitmapImage(new Uri(pngPath));
            }
        }
        catch
        {
            // 非关键视觉资源异常不阻塞主窗口启动
        }

        _settings = SettingsStore.Load();
        _usageMode = SettingsStore.ParseMode(_settings.UsageMode);
        _insightsTab = string.Equals(_settings.InsightsTab, "quota", StringComparison.OrdinalIgnoreCase) ? "quota" : "usage";
        _isWideMode = true;
        _installedCustomSkins = SkinStoreService.LoadInstalledCustomSkins();
        _activeSkin = SkinStoreService.ResolveActiveSkin(_settings.ThemeSkin);
        _appearanceMode = ThemeSkinCatalog.ParseAppearance(_settings.AppearanceMode);
        _cliInfo = CodexService.DetectCodexCli();

        ApplyThemeAndSkin();
        ApplyWindowLayoutMode(resizeWindow: true);

        SettingsVersionText.Text = $"v{UpdateService.CurrentVersion}";
        UpdateStatusText.Text = $"当前版本 v{UpdateService.CurrentVersion}";

        _suppressToggleEvents = true;
        StartupToggle.IsOn = SettingsStore.IsLaunchAtStartupEnabled();
        AutoUpdateToggle.IsOn = _settings.AutoCheckUpdates;
        if (_settings.SeamlessModeEnabled && !_settings.AutoRelayEnabled)
        {
            _settings.AutoRelayEnabled = true;
            SettingsStore.Save(_settings);
        }
        SeamlessToggle.IsOn = _settings.SeamlessModeEnabled;
        InitWakeUpControls();
        _suppressToggleEvents = false;

        TrayIcon.LeftClickCommand = new SimpleCommand(ShowMainWindow);

        ApplyModeUI();
        ApplyInsightsTabUI();
        RefreshWakeUpUI();
        RefreshSeamlessUI();
        RefreshCliUI();

        _wakeUpTimer.Interval = TimeSpan.FromSeconds(30);
        _wakeUpTimer.Tick += (_, _) =>
        {
            CheckScheduledWakeUp();
            CheckAutoRelayIfNeeded();
            _ = ReconcileOrCleanSeamlessAsync();
        };
        _wakeUpTimer.Start();

        _localWatchTimer.Interval = TimeSpan.FromSeconds(5);
        _localWatchTimer.Tick += (_, _) => _ = PollLocalExhaustionSignalAsync();
        _localWatchTimer.Start();

        // 从任务栏恢复最小化窗口时回到主界面，普通焦点切换保留紧凑模式。
        bool minimized = false;
        AppWindow.Changed += (_, change) =>
        {
            if (!change.DidPresenterChange || AppWindow.Presenter is not OverlappedPresenter presenter) return;
            var restored = minimized && presenter.State != OverlappedPresenterState.Minimized;
            minimized = presenter.State == OverlappedPresenterState.Minimized;
            if (restored && !_isWideMode) DispatcherQueue.TryEnqueue(ShowMainWindow);
        };

        Closed += (_, _) =>
        {
            _wakeUpTimer.Stop();
            _localWatchTimer.Stop();
            _seamlessEngine.Dispose();
        };

        _ = ReconcileSeamlessOnStartupAsync();
        _ = LoadAccountsAsync(refreshApi: false);
        _ = LoadTokenStatsAsync();
        _ = LoadQuotaHistoryAsync();
        _ = LoadTiboAsync();
        if (_settings.AutoCheckUpdates)
            _ = CheckUpdatesAsync(userInitiated: false);
    }

    internal void StartInTray()
    {
        // 先让托盘控件随可视树加载，期间不抢占输入焦点。
        AppWindow.IsShownInSwitchers = false;
        RootGrid.Loaded += HideAfterTrayLoaded;
        AppWindow.Show(false);
    }

    private void HideAfterTrayLoaded(object sender, RoutedEventArgs e)
    {
        RootGrid.Loaded -= HideAfterTrayLoaded;
        AppWindow.Hide();
    }

    internal void ShowMainWindow()
    {
        RootGrid.Loaded -= HideAfterTrayLoaded;
        AppWindow.IsShownInSwitchers = true;
        if (AppWindow.Presenter is OverlappedPresenter presenter && presenter.State == OverlappedPresenterState.Minimized)
            presenter.Restore();
        if (!_isWideMode)
        {
            if (SettingsView.Visibility == Visibility.Visible) _wideNavTab = "settings";
            _isWideMode = true;
            SettingsBackBtn.Visibility = Visibility.Collapsed;
            ApplyWindowLayoutMode(resizeWindow: true);
            RenderAccounts(_accounts);
        }
        AppWindow.Show();
        Activate();
    }

    private void OnTrayShowClicked(object sender, RoutedEventArgs e) => ShowMainWindow();

    private void OnQuitClicked(object sender, RoutedEventArgs e)
    {
        _wakeUpTimer.Stop();
        _seamlessEngine.Dispose();
        TrayIcon.Dispose();
        Application.Current.Exit();
    }

    private void OnToggleWideModeClicked(object sender, RoutedEventArgs e)
    {
        _isWideMode = !_isWideMode;
        ApplyWindowLayoutMode(resizeWindow: true);
        RenderAccounts(_accounts);
    }

    private void HideAllRightViews()
    {
        MainView.Visibility = Visibility.Collapsed;
        AnalyticsView.Visibility = Visibility.Collapsed;
        SessionsView.Visibility = Visibility.Collapsed;
        CleanerView.Visibility = Visibility.Collapsed;
        ConfigView.Visibility = Visibility.Collapsed;
        HealthView.Visibility = Visibility.Collapsed;
        SkinsView.Visibility = Visibility.Collapsed;
        SettingsView.Visibility = Visibility.Collapsed;
    }

    private void OnNavWorkbenchClicked(object sender, RoutedEventArgs e)
    {
        _wideNavTab = "workbench";
        HideAllRightViews();
        MainView.Visibility = Visibility.Visible;
        ApplyWindowLayoutMode(resizeWindow: false);
    }

    private void OnNavPoolClicked(object sender, RoutedEventArgs e)
    {
        _wideNavTab = "pool";
        HideAllRightViews();
        MainView.Visibility = Visibility.Visible;
        ApplyWindowLayoutMode(resizeWindow: false);
    }

    private void OnNavAnalyticsClicked(object sender, RoutedEventArgs e)
    {
        _wideNavTab = "analytics";
        HideAllRightViews();
        AnalyticsView.Visibility = Visibility.Visible;
        RefreshWideSidebarSelection();
        RenderAnalyticsView();
    }

    private void OnNavSessionsClicked(object sender, RoutedEventArgs e)
    {
        _wideNavTab = "sessions";
        HideAllRightViews();
        SessionsView.Visibility = Visibility.Visible;
        RefreshWideSidebarSelection();
        _ = EnsureSessionsLoadedAsync(force: false);
    }

    private void OnNavCleanerClicked(object sender, RoutedEventArgs e)
    {
        _wideNavTab = "cleaner";
        HideAllRightViews();
        CleanerView.Visibility = Visibility.Visible;
        RefreshWideSidebarSelection();
        if (_diskScanSummary is null) _ = ScanDiskAsync();
        else RenderDiskCleaner();
    }

    private void OnNavConfigClicked(object sender, RoutedEventArgs e)
    {
        _wideNavTab = "config";
        HideAllRightViews();
        ConfigView.Visibility = Visibility.Visible;
        RefreshWideSidebarSelection();
        LoadConfigCenterUI();
    }

    private void OnNavHealthClicked(object sender, RoutedEventArgs e)
    {
        _wideNavTab = "health";
        HideAllRightViews();
        HealthView.Visibility = Visibility.Visible;
        RefreshWideSidebarSelection();
        _ = RunHealthCheckAsync();
    }

    private void OnNavSkinsClicked(object sender, RoutedEventArgs e)
    {
        _wideNavTab = "skins";
        HideAllRightViews();
        SkinsView.Visibility = Visibility.Visible;
        RefreshWideSidebarSelection();
        RenderSkinCenter();
        _ = RefreshSkinStoreAsync();
    }

    private void OnNavSettingsClicked(object sender, RoutedEventArgs e)
    {
        OnOpenSettingsClicked(sender, e);
    }

    private void RefreshWideSidebarSelection()
    {
        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        NavWorkbenchBtn.Style = _wideNavTab == "workbench" ? accentStyle : null;
        NavPoolBtn.Style = _wideNavTab == "pool" ? accentStyle : null;
        NavAnalyticsBtn.Style = _wideNavTab == "analytics" ? accentStyle : null;
        NavSessionsBtn.Style = _wideNavTab == "sessions" ? accentStyle : null;
        NavCleanerBtn.Style = _wideNavTab == "cleaner" ? accentStyle : null;
        NavConfigBtn.Style = _wideNavTab == "config" ? accentStyle : null;
        NavHealthBtn.Style = _wideNavTab == "health" ? accentStyle : null;
        NavSkinsBtn.Style = _wideNavTab == "skins" ? accentStyle : null;
        NavSettingsBtn.Style = _wideNavTab == "settings" ? accentStyle : null;
        NavPoolBtn.Content = $"号池管理 ({_accounts.Count})";
        NavSkinsBtn.Content = $"皮肤中心 ({SkinStoreService.BuiltInSkins.Count + _installedCustomSkins.Count})";
        var summary = FormatPoolSummarySuffix(_accounts).TrimStart(' ', '·');
        SidebarPoolSummaryText.Text = string.IsNullOrEmpty(summary) ? $"{_accounts.Count} 个账号" : summary;
    }

    // MARK: - One-Click Theme Skin & Appearance

    private static Color ParseHexColor(string hex, byte alpha = 255)
    {
        var clean = hex.TrimStart('#');
        if (clean.Length != 6) return Color.FromArgb(alpha, 10, 122, 255);
        var r = Convert.ToByte(clean[..2], 16);
        var g = Convert.ToByte(clean[2..4], 16);
        var b = Convert.ToByte(clean[4..6], 16);
        return Color.FromArgb(alpha, r, g, b);
    }

    private void SetThemeSkin(AppThemeSkin skin)
    {
        var key = ThemeSkinCatalog.PaletteFor(skin).Key;
        var pkg = SkinStoreService.ResolveActiveSkin(key);
        SelectSkinPackage(pkg);
    }

    private void SelectSkinPackage(SkinPackage skin)
    {
        _activeSkin = skin;
        _settings.ThemeSkin = skin.Id;
        SettingsStore.Save(_settings);
        ApplyThemeAndSkin();
        if (_wideNavTab == "analytics") RenderAnalyticsView();
        if (_wideNavTab == "skins") RenderSkinCenter();
    }

    private void SetAppearanceMode(AppAppearanceMode mode)
    {
        _appearanceMode = mode;
        _settings.AppearanceMode = mode switch
        {
            AppAppearanceMode.Light => "light",
            AppAppearanceMode.Dark => "dark",
            _ => "system"
        };
        SettingsStore.Save(_settings);
        ApplyThemeAndSkin();
    }

    private void OnCycleAppearanceClicked(object sender, RoutedEventArgs e)
    {
        var next = _appearanceMode switch
        {
            AppAppearanceMode.System => AppAppearanceMode.Light,
            AppAppearanceMode.Light => AppAppearanceMode.Dark,
            _ => AppAppearanceMode.System
        };
        SetAppearanceMode(next);
    }

    private void OnAppearanceSystemClicked(object sender, RoutedEventArgs e) => SetAppearanceMode(AppAppearanceMode.System);
    private void OnAppearanceLightClicked(object sender, RoutedEventArgs e) => SetAppearanceMode(AppAppearanceMode.Light);
    private void OnAppearanceDarkClicked(object sender, RoutedEventArgs e) => SetAppearanceMode(AppAppearanceMode.Dark);

    // 动态卡片共用画刷实例，切换外观时原地更新，保留输入状态和滚动位置。
    private readonly Dictionary<string, SolidColorBrush> _deckBrushes = new();
    private SolidColorBrush Ink => DeckBrush("TextFillColorPrimaryBrush");
    private SolidColorBrush MutedInk => DeckBrush("TextFillColorSecondaryBrush");

    private Color DeckColor(string key)
    {
        var theme = RootGrid.ActualTheme == ElementTheme.Dark ? "Dark" : "Light";
        var palette = (ResourceDictionary)Application.Current.Resources.ThemeDictionaries[theme];
        return ((SolidColorBrush)palette[key]).Color;
    }

    private SolidColorBrush DeckBrush(string key)
    {
        if (!_deckBrushes.TryGetValue(key, out var brush))
            _deckBrushes[key] = brush = new SolidColorBrush(DeckColor(key));
        return brush;
    }

    private void RefreshDeckBrushes()
    {
        foreach (var (key, brush) in _deckBrushes)
            brush.Color = DeckColor(key);
        DrawQuotaCanvas();
    }

    private void ApplyThemeAndSkin()
    {
        var skin = _activeSkin;
        RootGrid.RequestedTheme = skin.ForceDark
            ? ElementTheme.Dark
            : (skin.ForceLight
                ? ElementTheme.Light
                : _appearanceMode switch
                {
                    AppAppearanceMode.Light => ElementTheme.Light,
                    AppAppearanceMode.Dark => ElementTheme.Dark,
                    _ => ElementTheme.Default
                });

        if (string.Equals(skin.Id, "classic", StringComparison.OrdinalIgnoreCase) || skin.WindowBgOpacity <= 0.01)
        {
            AmbientWashOverlay.Background = null;
        }
        else
        {
            byte bgAlpha = (byte)Math.Clamp((int)Math.Round(skin.WindowBgOpacity * (skin.ForceDark ? 210 : 145)), 36, 220);
            AmbientWashOverlay.Background = new LinearGradientBrush
            {
                StartPoint = new Point(0, 0),
                EndPoint = new Point(1, 1),
                GradientStops =
                {
                    new GradientStop { Color = ParseHexColor(skin.WindowBgStartHex, bgAlpha), Offset = 0 },
                    new GradientStop { Color = ParseHexColor(skin.WindowBgMidHex, bgAlpha), Offset = 0.5 },
                    new GradientStop { Color = ParseHexColor(skin.WindowBgEndHex, (byte)Math.Max(24, bgAlpha - 25)), Offset = 1 }
                }
            };
        }

        RefreshDeckBrushes();
        SidebarSkinLabel.Text = skin.Name;
        SettingsSkinSubtitleText.Text = $"{skin.Name} · {skin.Subtitle}";
        SidebarAppearanceBtn.Content = _appearanceMode switch
        {
            AppAppearanceMode.Light => "☀",
            AppAppearanceMode.Dark => "☾",
            _ => "◐"
        };

        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        AppearSystemBtn.Style = _appearanceMode == AppAppearanceMode.System ? accentStyle : null;
        AppearLightBtn.Style = _appearanceMode == AppAppearanceMode.Light ? accentStyle : null;
        AppearDarkBtn.Style = _appearanceMode == AppAppearanceMode.Dark ? accentStyle : null;

        BuildSkinSwatchStrip(SidebarSkinSwatches, size: 17, fontSize: 8);
        BuildSkinSwatchStrip(SettingsSkinSwatches, size: 24, fontSize: 10);
    }

    private void BuildSkinSwatchStrip(StackPanel host, double size, double fontSize)
    {
        host.Children.Clear();
        var list = SkinStoreService.BuiltInSkins.Concat(_installedCustomSkins).Take(6).ToList();
        if (!list.Any(s => string.Equals(s.Id, _activeSkin.Id, StringComparison.OrdinalIgnoreCase)) && list.Count > 0)
            list[^1] = _activeSkin;

        foreach (var item in list)
        {
            bool selected = string.Equals(item.Id, _activeSkin.Id, StringComparison.OrdinalIgnoreCase);
            var btn = new Button
            {
                Width = size + 4,
                Height = size + 4,
                MinWidth = 0,
                MinHeight = 0,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius((size + 4) / 2.0),
                BorderThickness = new Thickness(selected ? 2 : 0.8),
                BorderBrush = selected
                    ? new SolidColorBrush(Colors.White)
                    : new SolidColorBrush(Color.FromArgb(60, 255, 255, 255)),
                Background = new LinearGradientBrush
                {
                    StartPoint = new Point(0, 0),
                    EndPoint = new Point(1, 1),
                    GradientStops =
                    {
                        new GradientStop { Color = ParseHexColor(item.AccentHex), Offset = 0 },
                        new GradientStop { Color = ParseHexColor(item.SecondaryHex), Offset = 1 }
                    }
                },
                Content = selected ? new TextBlock { Text = "✓", FontSize = fontSize, Foreground = new SolidColorBrush(Colors.White), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center } : null
            };
            var captured = item;
            ToolTipService.SetToolTip(btn, $"一键换肤：{item.Name}");
            btn.Click += (_, _) => SelectSkinPackage(captured);
            host.Children.Add(btn);
        }
    }

    // MARK: - Multi-Dimension Billing Analytics

    private void OnAnalyticsRangeTodayClicked(object sender, RoutedEventArgs e) { _analyticsRange = "today"; RenderAnalyticsView(); }
    private void OnAnalyticsRangeWeekClicked(object sender, RoutedEventArgs e) { _analyticsRange = "week"; RenderAnalyticsView(); }
    private void OnAnalyticsRangeMonthClicked(object sender, RoutedEventArgs e) { _analyticsRange = "month"; RenderAnalyticsView(); }
    private void OnAnalyticsWin7Clicked(object sender, RoutedEventArgs e) { _analyticsDailyWindow = 7; RenderAnalyticsView(); }
    private void OnAnalyticsWin30Clicked(object sender, RoutedEventArgs e) { _analyticsDailyWindow = 30; RenderAnalyticsView(); }

    private void RenderAnalyticsView()
    {
        if (_tokenSummary is null)
        {
            AnaKpi1Value.Text = "统计中…";
            return;
        }
        var summary = _tokenSummary;
        var bd = summary.BreakdownFor(_analyticsRange);
        var fc = summary.Forecast;
        var classic = string.Equals(_activeSkin.Id, "classic", StringComparison.OrdinalIgnoreCase);
        var accentBrush = classic ? Ink : new SolidColorBrush(ParseHexColor(_activeSkin.AccentHex));
        var secondBrush = classic ? Ink : new SolidColorBrush(ParseHexColor(_activeSkin.SecondaryHex));

        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        AnalyticsTodayBtn.Style = _analyticsRange == "today" ? accentStyle : null;
        AnalyticsWeekBtn.Style = _analyticsRange == "week" ? accentStyle : null;
        AnalyticsMonthBtn.Style = _analyticsRange == "month" ? accentStyle : null;
        AnaWin7Btn.Style = _analyticsDailyWindow == 7 ? accentStyle : null;
        AnaWin30Btn.Style = _analyticsDailyWindow == 30 ? accentStyle : null;

        var rangeLabel = _analyticsRange switch { "today" => "今日", "week" => "7天", _ => "本月" };
        AnaKpi1Title.Text = $"{rangeLabel}折算价值（{TokenStatsService.FormatCny(bd.EstimatedCostUsd)}）";
        AnaKpi1Value.Text = TokenStatsService.FormatUsd(bd.EstimatedCostUsd);
        AnaKpi1Sub.Text = $"缓存省下 ≈ {TokenStatsService.FormatUsd(bd.CacheSavedUsd)} ({TokenStatsService.FormatCny(bd.CacheSavedUsd)})";

        AnaKpi2Value.Text = TokenStatsService.FormatUsd(fc.MonthForecastUsd);
        AnaKpi2Sub.Text = $"{TokenStatsService.FormatCny(fc.MonthForecastUsd)} · 日均 {TokenStatsService.FormatUsd(fc.RecentDailyAvgUsd)} · ≈ Plus {Math.Max(0, fc.PlusValueMultiple):0}×";

        AnaKpi3Value.Text = TokenStatsService.FormatTokens(bd.TotalTokens);
        AnaKpi3Sub.Text = bd.CacheHitRate is int hr ? $"缓存命中 {hr}% · 输出 {TokenStatsService.FormatTokens(bd.OutputTokens)}" : $"输出 {TokenStatsService.FormatTokens(bd.OutputTokens)}";

        var peakHour = bd.Hourly.MaxBy(h => h.TotalTokens);
        AnaKpi4Value.Text = $"{bd.Projects.Count} 个项目";
        AnaKpi4Sub.Text = peakHour is not null && peakHour.TotalTokens > 0
            ? $"{bd.SessionCount} 会话 · {bd.Accounts.Count} 账号 · 高峰 {peakHour.Hour:D2}时"
            : $"{bd.SessionCount} 会话 · {bd.Accounts.Count} 账号";

        // Daily trend chart
        AnaDailyChartGrid.Children.Clear();
        AnaDailyChartGrid.ColumnDefinitions.Clear();
        var slice = summary.Days.Take(_analyticsDailyWindow).Reverse().ToList();
        var maxCost = Math.Max(0.01, slice.Select(d => d.EstimatedCostUsd).DefaultIfEmpty(0).Max());
        for (int i = 0; i < slice.Count; i++)
        {
            var d = slice[i];
            AnaDailyChartGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var ratio = d.EstimatedCostUsd / maxCost;
            var h = d.TotalTokens > 0 ? Math.Max(4, Math.Sqrt(ratio) * 62) : 2.5;
            bool isToday = d.DayKey == summary.Today.DayKey;
            var bar = new Border
            {
                Height = h,
                CornerRadius = new CornerRadius(2),
                VerticalAlignment = VerticalAlignment.Bottom,
                Background = isToday ? accentBrush : DeckBrush("ControlStrongFillColorDefaultBrush"),
                Opacity = isToday ? 1.0 : (d.TotalTokens > 0 ? 0.58 : 0.15)
            };
            ToolTipService.SetToolTip(bar, $"{TokenStatsService.ShortDayLabel(d.DayKey)} · {TokenStatsService.FormatTokens(d.TotalTokens)} · {TokenStatsService.FormatUsd(d.EstimatedCostUsd)} ({TokenStatsService.FormatCny(d.EstimatedCostUsd)})");
            Grid.SetColumn(bar, i);
            AnaDailyChartGrid.Children.Add(bar);
        }

        // 24h hourly chart
        AnaHourlyChartGrid.Children.Clear();
        AnaHourlyChartGrid.ColumnDefinitions.Clear();
        var maxHrTok = Math.Max(1L, bd.Hourly.Select(x => x.TotalTokens).DefaultIfEmpty(0).Max());
        AnaHourlyPeak.Text = peakHour is not null && peakHour.TotalTokens > 0 ? $"峰值 {peakHour.Hour:D2}时" : "";
        for (int i = 0; i < bd.Hourly.Count; i++)
        {
            var hourItem = bd.Hourly[i];
            AnaHourlyChartGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var h = hourItem.TotalTokens > 0 ? Math.Max(4, Math.Sqrt((double)hourItem.TotalTokens / maxHrTok) * 62) : 2.5;
            bool isPeak = peakHour is not null && hourItem.Hour == peakHour.Hour && hourItem.TotalTokens > 0;
            var bar = new Border
            {
                Height = h,
                CornerRadius = new CornerRadius(2),
                VerticalAlignment = VerticalAlignment.Bottom,
                Background = isPeak ? secondBrush : DeckBrush("ControlStrongFillColorDefaultBrush"),
                Opacity = isPeak ? 1.0 : (hourItem.TotalTokens > 0 ? 0.58 : 0.15)
            };
            ToolTipService.SetToolTip(bar, $"{hourItem.Hour:D2}:00–{hourItem.Hour:D2}:59 · {TokenStatsService.FormatTokens(hourItem.TotalTokens)} · {TokenStatsService.FormatUsd(hourItem.EstimatedCostUsd)}");
            Grid.SetColumn(bar, i);
            AnaHourlyChartGrid.Children.Add(bar);
        }

        var denom = Math.Max(0.0001, bd.EstimatedCostUsd);

        AnaProjectsTitle.Text = $"项目分布（共 {bd.Projects.Count} 个）";
        AnaProjectsList.Children.Clear();
        foreach (var p in bd.Projects.Take(8))
            AnaProjectsList.Children.Add(BuildAnalyticsRankRow(p.DisplayName, $"{p.SessionCount} 会话", p.TotalTokens, p.EstimatedCostUsd, p.EstimatedCostUsd / denom, accentBrush, p.ProjectPath));
        if (bd.Projects.Count == 0)
            AnaProjectsList.Children.Add(new TextBlock { Text = "该周期内暂无项目记录", FontSize = 11, Foreground = DeckBrush("TextFillColorSecondaryBrush") });

        AnaAccountsTitle.Text = $"账号分布（共 {bd.Accounts.Count} 个）";
        AnaAccountsList.Children.Clear();
        foreach (var a in bd.Accounts)
        {
            var matched = _accounts.FirstOrDefault(x => x.UniqueId == a.AccountKey || x.AccountKey == a.AccountKey);
            var title = matched is not null
                ? matched.DisplayName
                : (a.AccountKey is "" or "unknown" ? "未归属会话" : $"历史账号 · {a.AccountKey.Split(':').Last()[..Math.Min(8, a.AccountKey.Split(':').Last().Length)]}");
            var tag = matched?.PlanDisplay ?? $"{a.SessionCount} 会话";
            var brush = matched?.Number == 2 ? secondBrush : accentBrush;
            AnaAccountsList.Children.Add(BuildAnalyticsRankRow(title, tag, a.TotalTokens, a.EstimatedCostUsd, a.EstimatedCostUsd / denom, brush, matched?.Email));
        }
        if (bd.Accounts.Count == 0)
            AnaAccountsList.Children.Add(new TextBlock { Text = "该周期内暂无账号记录", FontSize = 11, Foreground = DeckBrush("TextFillColorSecondaryBrush") });

        AnaModelsTitle.Text = $"模型分布（共 {bd.Models.Count} 种）";
        AnaModelsList.Children.Clear();
        foreach (var m in bd.Models.Take(8))
        {
            var pct = (int)Math.Round(Math.Clamp(m.EstimatedCostUsd / denom, 0, 1) * 100);
            AnaModelsList.Children.Add(BuildAnalyticsRankRow(m.DisplayName, $"{pct}%", m.TotalTokens, m.EstimatedCostUsd, m.EstimatedCostUsd / denom, secondBrush, null));
        }
        if (bd.Models.Count == 0)
            AnaModelsList.Children.Add(new TextBlock { Text = "该周期内暂无模型记录", FontSize = 11, Foreground = DeckBrush("TextFillColorSecondaryBrush") });
    }

    private UIElement BuildAnalyticsRankRow(string title, string tag, long tokens, double costUsd, double share, Brush color, string? tooltip)
    {
        var wrap = new StackPanel { Spacing = 3 };
        var row = new Grid { ColumnSpacing = 6 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(52) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(56) });

        var left = new Grid { ColumnSpacing = 5 };
        left.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        left.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        left.Children.Add(new TextBlock { Text = title, FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.Medium, TextTrimming = TextTrimming.CharacterEllipsis });
        var tagBorder = new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(5, 1, 5, 1),
            Background = DeckBrush("SubtleFillColorSecondaryBrush"),
            Child = new TextBlock { Text = tag, FontSize = 11, Foreground = DeckBrush("TextFillColorSecondaryBrush") }
        };
        Grid.SetColumn(tagBorder, 1);
        left.Children.Add(tagBorder);
        Grid.SetColumn(left, 0);
        row.Children.Add(left);

        var tokTb = new TextBlock { Text = TokenStatsService.FormatTokens(tokens), FontSize = 11, HorizontalTextAlignment = TextAlignment.Right, Foreground = DeckBrush("TextFillColorSecondaryBrush") };
        Grid.SetColumn(tokTb, 1);
        row.Children.Add(tokTb);

        var usdTb = new TextBlock { Text = TokenStatsService.FormatUsd(costUsd), FontSize = 11, HorizontalTextAlignment = TextAlignment.Right, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = color };
        Grid.SetColumn(usdTb, 2);
        row.Children.Add(usdTb);

        var cnyTb = new TextBlock { Text = TokenStatsService.FormatCny(costUsd), FontSize = 11, HorizontalTextAlignment = TextAlignment.Right, Foreground = DeckBrush("TextFillColorTertiaryBrush") };
        Grid.SetColumn(cnyTb, 3);
        row.Children.Add(cnyTb);

        wrap.Children.Add(row);
        wrap.Children.Add(new ProgressBar { Minimum = 0, Maximum = 1, Value = Math.Clamp(share, 0, 1), Height = 4, Foreground = color });
        if (!string.IsNullOrWhiteSpace(tooltip)) ToolTipService.SetToolTip(wrap, tooltip);
        return wrap;
    }

    private void ResizePanel(int width, int height)
    {
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var scale = RootGrid.XamlRoot?.RasterizationScale ?? 1.0;
        AppWindow.Resize(new SizeInt32(Math.Min(area.Width, (int)Math.Round(width * scale)),
            Math.Min(area.Height, (int)Math.Round(height * scale))));
    }

    private void ApplyWindowLayoutMode(bool resizeWindow)
    {
        if (_isWideMode)
        {
            WinSidebarColDef.Width = new GridLength(204, GridUnitType.Pixel);
            WinSidebarBorder.Visibility = Visibility.Visible;
            if (_wideNavTab == "pool")
            {
                if (ReferenceEquals(RightScrollViewer.Content, SecondaryCardsHost))
                    RightScrollViewer.Content = null;
                if (LeftContentStack.Children.Contains(SecondaryCardsHost))
                    LeftContentStack.Children.Remove(SecondaryCardsHost);
                LeftColumnDef.Width = new GridLength(1, GridUnitType.Star);
                RightColumnDef.Width = new GridLength(0, GridUnitType.Pixel);
                RightScrollViewer.Visibility = Visibility.Collapsed;
            }
            else
            {
                if (LeftContentStack.Children.Contains(SecondaryCardsHost))
                    LeftContentStack.Children.Remove(SecondaryCardsHost);
                if (!ReferenceEquals(RightScrollViewer.Content, SecondaryCardsHost))
                    RightScrollViewer.Content = SecondaryCardsHost;
                LeftColumnDef.Width = new GridLength(390, GridUnitType.Pixel);
                RightColumnDef.Width = new GridLength(1, GridUnitType.Star);
                RightScrollViewer.Visibility = Visibility.Visible;
            }
            WideModeIcon.Glyph = "\uE73F";
            CockpitHeroBorder.Visibility = _wideNavTab == "workbench" ? Visibility.Visible : Visibility.Collapsed;
            RefreshWideSidebarSelection();
            UpdateCockpitHero();
            if (resizeWindow) ResizePanel(1140, 764);
        }
        else
        {
            WinSidebarColDef.Width = new GridLength(0, GridUnitType.Pixel);
            WinSidebarBorder.Visibility = Visibility.Collapsed;
            CockpitHeroBorder.Visibility = Visibility.Collapsed;
            if (ReferenceEquals(RightScrollViewer.Content, SecondaryCardsHost))
                RightScrollViewer.Content = null;
            if (!LeftContentStack.Children.Contains(SecondaryCardsHost))
                LeftContentStack.Children.Add(SecondaryCardsHost);
            LeftColumnDef.Width = new GridLength(1, GridUnitType.Star);
            RightColumnDef.Width = new GridLength(0, GridUnitType.Pixel);
            RightScrollViewer.Visibility = Visibility.Collapsed;
            WideModeIcon.Glyph = "\uE740";
            if (resizeWindow) ResizePanel(440, 740);
        }
    }

    private string FormatPoolSummarySuffix(List<AccountInfo> accounts)
    {
        if (accounts.Count <= 1) return "";
        int sum5h = 0, cnt5h = 0, sumWk = 0, cntWk = 0;
        foreach (var a in accounts.Where(x => !x.NeedsRelogin))
        {
            if (a.FiveHourRemaining is int r5) { sum5h += r5; cnt5h++; }
            if (a.WeeklyRemaining is int rw) { sumWk += rw; cntWk++; }
        }
        if (cnt5h > 0 && cntWk > 0) return $" · 池 5h {sum5h}% 周 {sumWk}%";
        if (cntWk > 0) return $" · 池周 {sumWk}%";
        if (cnt5h > 0) return $" · 池 5h {sum5h}%";
        return "";
    }

    private void OnAccountSearchChanged(object sender, TextChangedEventArgs e)
    {
        _accountSearch = AccountSearchBox.Text?.Trim() ?? "";
        RenderAccountCardsOnly();
    }

    private void OnFilterAllClicked(object sender, RoutedEventArgs e) { _accountFilter = "all"; RenderAccountCardsOnly(); }
    private void OnFilterAvailClicked(object sender, RoutedEventArgs e) { _accountFilter = "avail"; RenderAccountCardsOnly(); }
    private void OnFilterExhaustedClicked(object sender, RoutedEventArgs e) { _accountFilter = "exhausted"; RenderAccountCardsOnly(); }

    private void OnCycleAccountSortClicked(object sender, RoutedEventArgs e)
    {
        _accountSort = _accountSort switch
        {
            "reset" => "number",
            "number" => "quota",
            _ => "reset"
        };
        RenderAccountCardsOnly();
    }

    private void OnOpenSettingsClicked(object sender, RoutedEventArgs e)
    {
        _cliInfo = CodexService.DetectCodexCli();
        RefreshCliUI();
        if (_isWideMode)
        {
            _wideNavTab = "settings";
            RefreshWideSidebarSelection();
        }
        SettingsBackBtn.Visibility = _isWideMode ? Visibility.Collapsed : Visibility.Visible;
        HideAllRightViews();
        SettingsView.Visibility = Visibility.Visible;
    }

    private void OnCloseSettingsClicked(object sender, RoutedEventArgs e)
    {
        HideAllRightViews();
        MainView.Visibility = Visibility.Visible;
        _wideNavTab = "workbench";
        if (_isWideMode) RefreshWideSidebarSelection();
    }

    private void OnAddAccountClicked(object sender, RoutedEventArgs e)
    {
        var currentActive = _accounts.FirstOrDefault(a => a.Active);
        if (currentActive is not null)
        {
            CodexService.OpenDeviceLoginInTerminal(currentActive.SwitchKey, currentActive.DisplayName);
            ShowBanner($"已在终端打开官方设备码登录，完成后自动保持使用 {currentActive.DisplayName}，点「刷新额度」即可看到新账号。");
        }
        else
        {
            CodexService.OpenDeviceLoginInTerminal();
            ShowBanner("已在终端打开官方设备码登录，完成后点击「刷新额度」即可看到新账号。");
        }
    }

    private void OpenDeviceLoginForRelogin(AccountInfo target)
    {
        var currentActive = _accounts.FirstOrDefault(a => a.Active);
        if (!target.Active && currentActive is not null)
        {
            CodexService.OpenDeviceLoginInTerminal(currentActive.SwitchKey, currentActive.DisplayName);
            ShowBanner($"正在重新登录 {target.DisplayName}，完成后将继续保持使用 {currentActive.DisplayName}。");
        }
        else
        {
            CodexService.OpenDeviceLoginInTerminal();
            ShowBanner($"已在终端打开 {target.DisplayName} 的设备码重新登录，完成后点「刷新额度」。");
        }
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
        ApplyInsightsTabUI();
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
            if (_settings.SeamlessModeEnabled)
            {
                if (_seamlessEngine.IsDesktopAttachedToSeamless())
                {
                    CodexService.OpenDesktopApp();
                    return;
                }
                await PromptAndActivateSeamlessAsync();
                return;
            }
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
            CloseButtonText = "取消"
        };
        var result = await ShowDialogSafeAsync(dialog);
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
            LoadQuotaHistoryAsync(),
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
            if (refreshApi)
                _ = Task.Run(() => QuotaHistoryService.RecordAppSnapshot(accounts));
            RenderAccounts(accounts);
            if (_quotaSamples.Count > 0) RenderQuotaTrend();

            if (target is null)
            {
                StatusText.Text = $"更新于 {AppFormat.Time(DateTimeOffset.Now)}{FormatPoolSummarySuffix(accounts)}";
            }
            else if (target.IsVerifiedActive(accounts))
            {
                StatusText.Text = $"更新于 {AppFormat.Time(DateTimeOffset.Now)}";
                if (_usageMode == UsageMode.Cli)
                {
                    ShowBanner(_cliInfo.HasCodext
                        ? $"已切到 {target.DisplayName}（CLI 已同步，codext 直接生效）"
                        : $"已切到 {target.DisplayName}（CLI 已同步，新开终端会话生效）");
                }
                else if (_settings.SeamlessModeEnabled && _seamlessEngine.IsDesktopAttachedToSeamless())
                {
                    ShowBanner($"已切到 {target.DisplayName}，正在无感热重载后端（窗口不重启）…");
                    await Task.Run(() => _seamlessEngine.HotRestartBackend());
                    RefreshSeamlessUI();
                    ShowBanner($"⚡ 已无感切到 {target.DisplayName}（桌面窗口未重启，自动重连生效）");
                }
                else
                {
                    ShowBanner($"已切换到 {target.DisplayName}，请重启已打开的 ChatGPT 桌面端生效");
                }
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

    private AccountInfo? EffectiveActiveAccount
    {
        get
        {
            if (_usageMode == UsageMode.Desktop && SeamlessSwitchEngine.IsDesktopAppRunning() && !string.IsNullOrEmpty(_liveDesktopAccountKey))
            {
                var live = _accounts.FirstOrDefault(a => a.UniqueId == _liveDesktopAccountKey);
                if (live is not null) return live;
            }
            return _accounts.FirstOrDefault(a => a.Active);
        }
    }

    private bool IsDesktopAuthDesynced =>
        _usageMode == UsageMode.Desktop
        && SeamlessSwitchEngine.IsDesktopAppRunning()
        && !string.IsNullOrEmpty(_liveDesktopAccountKey)
        && _accounts.FirstOrDefault(a => a.Active) is AccountInfo authAcc
        && _accounts.Any(a => a.UniqueId == _liveDesktopAccountKey)
        && authAcc.UniqueId != _liveDesktopAccountKey;

    private void RenderAccounts(List<AccountInfo> accounts)
    {
        _accounts = accounts;
        bool seamlessAttached = _settings.SeamlessModeEnabled && _seamlessEngine.IsDesktopAttachedToSeamless();
        _liveDesktopAccountKey = (_usageMode == UsageMode.Desktop && SeamlessSwitchEngine.IsDesktopAppRunning() && !seamlessAttached)
            ? QuotaHistoryService.DetectLiveDesktopAccountKey(accounts: accounts)
            : null;
        CheckScheduledWakeUp();
        CheckAutoRelayIfNeeded();
        if (IsDesktopAuthDesynced && EffectiveActiveAccount is AccountInfo liveAcc && accounts.FirstOrDefault(a => a.Active) is AccountInfo authAcc)
        {
            ShowBanner($"桌面端实际运行 {liveAcc.DisplayName}，但本地凭据停在 {authAcc.DisplayName}（点击 {liveAcc.DisplayName} 卡片可静默对齐凭据）");
        }
        _recommendedAccount = CodexService.RecommendSwitchTarget(accounts);
        if (_recommendedAccount is AccountInfo rec)
        {
            RecommendBannerText.Text = $"额度告急 · 推荐切到 {rec.DisplayName}（剩余 {rec.HeadlineRemaining ?? 0}%）";
            RecommendBanner.Visibility = Visibility.Visible;
        }
        else
        {
            RecommendBanner.Visibility = Visibility.Collapsed;
        }

        RenderAccountCardsOnly();
        UpdateCockpitHero();
    }

    private void UpdateCockpitHero()
    {
        var active = EffectiveActiveAccount;
        if (active is null)
        {
            CockpitHeroRing.Value = 0;
            CockpitHeroPctText.Text = "--";
            CockpitHeroTitleText.Text = "尚未绑定账号";
            CockpitHeroSubText.Text = "点击右上角 + 按钮绑定账号";
        }
        else
        {
            int pct = active.HeadlineRemaining ?? 0;
            CockpitHeroRing.Value = Math.Clamp(pct, 0, 100);
            CockpitHeroPctText.Text = $"{pct}%";
            CockpitHeroTitleText.Text = $"{active.DisplayName}  ·  {active.PlanDisplay}";
            var wk = active.WeeklyRemaining is int w ? $"周余量 {w}%" : active.Email;
            var h5 = active.FiveHourRemaining is int f ? $"5h 余量 {f}% · " : "";
            CockpitHeroSubText.Text = $"{h5}{wk} · {(IsDesktopAuthDesynced ? "桌面实际运行中" : "当前活跃运行")}";
        }
        if (_tokenSummary is not null && _tokenSummary.Forecast.MonthForecastUsd > 0)
            CockpitHeroForecastText.Text = $"本月预告 {TokenStatsService.FormatUsd(_tokenSummary.Forecast.MonthForecastUsd)} (≈Plus {_tokenSummary.Forecast.PlusValueMultiple:0}×)";
        else
            CockpitHeroForecastText.Text = "";
        var strat = SeamlessSwitchEngine.ParseStrategy(_settings.AutoRelayStrategy);
        CockpitHeroStrategyText.Text = strat switch
        {
            AutoRelayStrategy.PriorityOrder => "策略：顺位优先 · 零阈值无感接力",
            AutoRelayStrategy.DepletedOnly => "策略：用完再切 · 零阈值无感接力",
            _ => "策略：重置优先 · 零阈值无感接力"
        };
    }

    private void RenderAccountCardsOnly()
    {
        var accounts = _accounts;
        if (_isWideMode) RefreshWideSidebarSelection();
        bool showFilter = accounts.Count > 3 || _isWideMode;
        AccountFilterBar.Visibility = showFilter && accounts.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (showFilter && accounts.Count > 0)
        {
            int availCount = accounts.Count(a => SeamlessSwitchEngine.IsHealthyWithQuota(a, 1));
            int exhCount = accounts.Count(a => !a.NeedsRelogin && SeamlessSwitchEngine.IsAccountExhausted(a));
            var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
            FilterAllBtn.Content = $"全部 {accounts.Count}";
            FilterAvailBtn.Content = $"可用 {availCount}";
            FilterExhaustedBtn.Content = $"耗尽 {exhCount}";
            FilterAllBtn.Style = _accountFilter == "all" ? accentStyle : null;
            FilterAvailBtn.Style = _accountFilter == "avail" ? accentStyle : null;
            FilterExhaustedBtn.Style = _accountFilter == "exhausted" ? accentStyle : null;
            AccountSortBtn.Content = _accountSort switch
            {
                "number" => "默认顺位 ⌄",
                "quota" => "余量最多 ⌄",
                _ => "最快重置 ⌄"
            };
        }

        AccountsPanel.Children.Clear();
        if (accounts.Count == 0 && _hasLoadedAccountsOnce)
        {
            var emptyCard = new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(16),
                BorderThickness = new Thickness(1),
                Background = DeckBrush("CardBackgroundFillColorDefaultBrush"),
                BorderBrush = DeckBrush("CardStrokeColorDefaultBrush")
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
                Foreground = DeckBrush("TextFillColorSecondaryBrush"),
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

        IEnumerable<AccountInfo> list = accounts;
        if (showFilter)
        {
            if (_accountFilter == "avail")
                list = list.Where(a => SeamlessSwitchEngine.IsHealthyWithQuota(a, 1));
            else if (_accountFilter == "exhausted")
                list = list.Where(a => !a.NeedsRelogin && SeamlessSwitchEngine.IsAccountExhausted(a));

            if (!string.IsNullOrWhiteSpace(_accountSearch))
            {
                var q = _accountSearch.ToLowerInvariant();
                list = list.Where(a => $"{a.DisplayName} {a.Email} {a.Alias} {a.PlanDisplay}".ToLowerInvariant().Contains(q));
            }

            var now = DateTimeOffset.UtcNow;
            list = _accountSort switch
            {
                "number" => list.OrderBy(a => a.Number),
                "quota" => list.OrderBy(a => a.NeedsRelogin).ThenByDescending(a => a.HeadlineRemaining ?? -1),
                _ => list.OrderByDescending(a => SeamlessSwitchEngine.IsHealthyWithQuota(a, 1))
                         .ThenBy(a => SeamlessSwitchEngine.EffectiveResetTimestamp(a, now))
                         .ThenByDescending(a => a.HeadlineRemaining ?? 0)
            };
        }

        var finalList = list.ToList();
        if (finalList.Count == 0)
        {
            AccountsPanel.Children.Add(new TextBlock
            {
                Text = "没有符合当前筛选条件的账号",
                Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
                Foreground = DeckBrush("TextFillColorSecondaryBrush"),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 14, 0, 14)
            });
            return;
        }

        foreach (var acc in finalList)
            AccountsPanel.Children.Add(BuildAccountCard(acc));
    }

    private async void OnSwitchRecommendedClicked(object sender, RoutedEventArgs e)
    {
        if (_recommendedAccount is AccountInfo rec)
            await LoadAccountsAsync(refreshApi: false, target: rec);
    }

    private UIElement BuildAccountCard(AccountInfo acc)
    {
        bool isLiveRunning = IsDesktopAuthDesynced && acc.UniqueId == _liveDesktopAccountKey;
        bool isPendingRestart = IsDesktopAuthDesynced && acc.Active;
        bool isVisuallyActive = IsDesktopAuthDesynced ? isLiveRunning : acc.Active;
        var border = new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(12),
            BorderThickness = new Thickness(1),
            Background = DeckBrush("CardBackgroundFillColorDefaultBrush"),
            BorderBrush = acc.NeedsRelogin || isPendingRestart || isVisuallyActive
                ? Ink : DeckBrush("CardStrokeColorDefaultBrush")
        };

        var root = new StackPanel { Spacing = 8 };

        // Top row
        var header = new Grid { ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var infoStack = new StackPanel { Spacing = 2 };
        var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        infoStack.Children.Add(new TextBlock
        {
            TextTrimming = TextTrimming.CharacterEllipsis,
            Text = $"{acc.DisplayName}  ·  {acc.PlanDisplay}",
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
            VerticalAlignment = VerticalAlignment.Center
        });
        if (!string.IsNullOrEmpty(_settings.PreferredAccountKey) && _settings.PreferredAccountKey == acc.UniqueId)
        {
            titleRow.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(6, 1, 6, 1),
                VerticalAlignment = VerticalAlignment.Center,
                Background = DeckBrush("SubtleFillColorSecondaryBrush"),
                Child = new TextBlock
                {
                    Text = "★ 优先",
                    FontSize = 11,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = Ink
                }
            });
        }
        if (acc.ResetCredits > 0)
        {
            var creditBtn = new Button
            {
                Content = $"重置卡×{acc.ResetCredits}",
                Padding = new Thickness(6, 1, 6, 1),
                FontSize = 11,
                CornerRadius = new CornerRadius(10),
                Foreground = Ink
            };
            ToolTipService.SetToolTip(creditBtn, "点击使用重置卡立即回满额度");
            creditBtn.Click += async (_, _) => await PromptRedeemResetCreditAsync(acc);
            titleRow.Children.Add(creditBtn);
        }
        if (titleRow.Children.Count > 0) infoStack.Children.Add(titleRow);
        infoStack.Children.Add(new TextBlock
        {
            Text = acc.Email,
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = DeckBrush("TextFillColorSecondaryBrush"),
            TextTrimming = TextTrimming.CharacterEllipsis
        });
        if (acc.NeedsRelogin)
        {
            infoStack.Children.Add(new TextBlock
            {
                TextWrapping = TextWrapping.Wrap,
                Text = $"⚠ {acc.AuthIssue ?? "登录已失效"} · 请重新登录",
                Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
                Foreground = Ink
            });
        }
        Grid.SetColumn(infoStack, 0);
        header.Children.Add(infoStack);

        var rightActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        if (acc.NeedsRelogin)
        {
            var reloginBtn = new Button { Content = "重新登录", Padding = new Thickness(10, 4, 10, 4) };
            reloginBtn.Click += (_, _) => OpenDeviceLoginForRelogin(acc);
            rightActions.Children.Add(reloginBtn);
        }
        else if (isLiveRunning)
        {
            var syncBtn = new Button
            {
                Content = "● 桌面运行中",
                Padding = new Thickness(9, 4, 9, 4),
                Foreground = Ink
            };
            ToolTipService.SetToolTip(syncBtn, "桌面端实际运行此账号；点击静默将本地 auth.json 对齐回此账号");
            syncBtn.Click += async (_, _) =>
            {
                await CodexService.SwitchAccountAsync(acc.SwitchKey);
                await LoadAccountsAsync(refreshApi: false);
                ShowBanner($"已静默将本地凭据对齐为 {acc.DisplayName}");
            };
            rightActions.Children.Add(syncBtn);
        }
        else if (isPendingRestart)
        {
            var pendingBadge = new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(8, 3, 8, 3),
                VerticalAlignment = VerticalAlignment.Center,
                Background = DeckBrush("SubtleFillColorSecondaryBrush"),
                Child = new TextBlock
                {
                    Text = "待重启生效",
                    FontSize = 11,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = Ink
                }
            };
            rightActions.Children.Add(pendingBadge);
        }
        else if (acc.Active)
        {
            var badge = new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(8, 3, 8, 3),
                VerticalAlignment = VerticalAlignment.Center,
                Background = DeckBrush("SubtleFillColorSecondaryBrush"),
                Child = new TextBlock
                {
                    Text = _usageMode == UsageMode.Cli ? "● CLI 当前" : "● 当前",
                    FontSize = 11,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = Ink
                }
            };
            rightActions.Children.Add(badge);
        }
        else
        {
            var switchBtn = new Button { Content = "切换", Padding = new Thickness(12, 4, 12, 4) };
            switchBtn.Click += async (_, _) => await LoadAccountsAsync(refreshApi: false, target: acc);
            rightActions.Children.Add(switchBtn);
        }

        // 账号管理菜单（设为优先 / 重命名备注 / 使用重置卡 / 重登 / 移除）
        var menuFlyout = new MenuFlyout();
        bool isPreferred = !string.IsNullOrEmpty(_settings.PreferredAccountKey) && _settings.PreferredAccountKey == acc.UniqueId;
        var prefItem = new MenuFlyoutItem { Text = isPreferred ? "取消优先消耗" : "★ 设为优先消耗" };
        prefItem.Click += (_, _) => TogglePreferredAccount(acc);
        menuFlyout.Items.Add(prefItem);
        var renameItem = new MenuFlyoutItem { Text = "重命名备注…" };
        renameItem.Click += async (_, _) => await PromptRenameAccountAsync(acc);
        menuFlyout.Items.Add(renameItem);
        if (acc.ResetCredits > 0)
        {
            var creditItem = new MenuFlyoutItem { Text = $"使用重置卡回满（剩余 {acc.ResetCredits} 张）" };
            creditItem.Click += async (_, _) => await PromptRedeemResetCreditAsync(acc);
            menuFlyout.Items.Add(creditItem);
        }
        var reloginItem = new MenuFlyoutItem { Text = "重新登录此账号" };
        reloginItem.Click += (_, _) => OpenDeviceLoginForRelogin(acc);
        menuFlyout.Items.Add(reloginItem);
        menuFlyout.Items.Add(new MenuFlyoutSeparator());
        var removeItem = new MenuFlyoutItem { Text = "移除账号" };
        removeItem.Click += async (_, _) => await PromptRemoveAccountAsync(acc);
        menuFlyout.Items.Add(removeItem);

        var moreBtn = new Button
        {
            Content = "⋯",
            Padding = new Thickness(6, 2, 6, 2),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Flyout = menuFlyout
        };
        ToolTipService.SetToolTip(moreBtn, "管理此账号（重命名 / 重登 / 移除）");
        rightActions.Children.Add(moreBtn);

        Grid.SetColumn(rightActions, 1);
        header.Children.Add(rightActions);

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
            Foreground = DeckBrush("TextFillColorSecondaryBrush")
        };
        Grid.SetColumn(labelText, 0);
        grid.Children.Add(labelText);

        var barColor = isActive || remaining is <= 25 ? Ink : MutedInk;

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
            Text = remaining is int v ? $"{(v <= 10 ? "! " : "")}{v}%" : "--",
            FontSize = 11,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            HorizontalTextAlignment = TextAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = remaining is null
                ? DeckBrush("TextFillColorSecondaryBrush")
                : barColor
        };
        Grid.SetColumn(pctText, 2);
        grid.Children.Add(pctText);

        var resetStr = remaining is null ? "—" : (AppFormat.ResetText(resetsAt) ?? "—");
        var resetText = new TextBlock
        {
            Text = resetStr,
            FontSize = 11,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = DeckBrush("TextFillColorTertiaryBrush")
        };
        Grid.SetColumn(resetText, 3);
        grid.Children.Add(resetText);

        return grid;
    }

    private async Task PromptRenameAccountAsync(AccountInfo acc)
    {
        var input = new TextBox { Text = acc.Alias ?? "", PlaceholderText = "例如：主力号、工作号（留空则清除）" };
        var dialog = new ContentDialog
        {
            Title = "重命名账号备注",
            Content = new StackPanel
            {
                Spacing = 8,
                Children =
                {
                    new TextBlock { Text = $"为 {acc.Email} 设置别名：", TextWrapping = TextWrapping.Wrap },
                    input
                }
            },
            PrimaryButtonText = "保存",
            CloseButtonText = "取消"
        };
        if (await ShowDialogSafeAsync(dialog) != ContentDialogResult.Primary) return;
        try
        {
            await CodexService.SetAliasAsync(input.Text, acc.AccountKey ?? acc.SwitchKey);
            ShowBanner(string.IsNullOrWhiteSpace(input.Text) ? "已清除别名" : $"已将备注修改为「{input.Text.Trim()}」");
            await LoadAccountsAsync(refreshApi: false);
        }
        catch (Exception ex) { ShowBanner($"修改备注失败：{AppFormat.ShortMessage(ex.Message)}"); }
    }

    private async Task PromptRemoveAccountAsync(AccountInfo acc)
    {
        var dialog = new ContentDialog
        {
            Title = $"确认移除账号 {acc.DisplayName}？",
            Content = $"将从本地档案中移除 {acc.Email}（不会注销网页端，可随时重新绑定）。",
            PrimaryButtonText = "移除",
            CloseButtonText = "取消"
        };
        if (await ShowDialogSafeAsync(dialog) != ContentDialogResult.Primary) return;
        try
        {
            await CodexService.RemoveAccountAsync(acc.AccountKey ?? acc.SwitchKey);
            ShowBanner($"已移除 {acc.DisplayName}");
            await LoadAccountsAsync(refreshApi: false);
        }
        catch (Exception ex) { ShowBanner($"移除失败：{AppFormat.ShortMessage(ex.Message)}"); }
    }

    private async Task PromptRedeemResetCreditAsync(AccountInfo acc)
    {
        var dialog = new ContentDialog
        {
            Title = $"使用重置卡回满 {acc.DisplayName}？",
            Content = $"当前可用重置卡 {acc.ResetCredits} 张，将消耗最早过期的一张立即恢复额度。",
            PrimaryButtonText = "立即激活",
            CloseButtonText = "取消"
        };
        if (await ShowDialogSafeAsync(dialog) != ContentDialogResult.Primary) return;
        try
        {
            await CodexService.RedeemResetCreditAsync(acc.AccountKey ?? acc.SwitchKey);
            ShowBanner($"{acc.DisplayName} 重置卡已激活，正在刷新额度…");
            await LoadAccountsAsync(refreshApi: true);
        }
        catch (Exception ex) { ShowBanner($"激活失败：{AppFormat.ShortMessage(ex.Message)}"); }
    }

    // MARK: - Token stats card

    private async Task LoadTokenStatsAsync()
    {
        var summary = await Task.Run(() => TokenStatsService.LoadSummary(dayCount: 31));
        _tokenSummary = summary;
        RenderTokenStats();
        UpdateCockpitHero();
        if (_wideNavTab == "analytics") RenderAnalyticsView();
    }

    private void OnTokenRangeTodayClicked(object sender, RoutedEventArgs e) { _tokenRange = "today"; RenderTokenStats(); }
    private void OnTokenRangeWeekClicked(object sender, RoutedEventArgs e) { _tokenRange = "week"; RenderTokenStats(); }
    private void OnTokenRangeMonthClicked(object sender, RoutedEventArgs e) { _tokenRange = "month"; RenderTokenStats(); }

    private void OnToggle7dClicked(object sender, RoutedEventArgs e)
    {
        _showTokenDetails = !_showTokenDetails;
        Toggle7dButton.Content = _showTokenDetails ? "收起每日明细 ⌃" : "展开 7 天明细 ⌄";
        TokenDetailsPanel.Visibility = _showTokenDetails ? Visibility.Visible : Visibility.Collapsed;
    }

    private void RenderTokenStats()
    {
        if (_tokenSummary is null) return;
        var summary = _tokenSummary;
        var today = summary.Today;
        var hovered = _hoveredTokenDayKey is not null
            ? summary.Days7.FirstOrDefault(d => d.DayKey == _hoveredTokenDayKey)
            : null;
        var isInspectingBar = hovered is not null;
        var active = hovered ?? today;

        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        RangeTodayBtn.Style = (_tokenRange == "today" && !isInspectingBar) ? accentStyle : null;
        RangeWeekBtn.Style = (_tokenRange == "week" && !isInspectingBar) ? accentStyle : null;
        RangeMonthBtn.Style = (_tokenRange == "month" && !isInspectingBar) ? accentStyle : null;

        long dispTokens;
        double dispCost;
        if (isInspectingBar)
        {
            var lbl = TokenStatsService.ShortDayLabel(active.DayKey);
            var mmdd = active.DayKey.Length >= 5 ? active.DayKey[5..] : active.DayKey;
            TokenHeaderText.Text = lbl == "今天" ? "今日用量" : (lbl == "昨天" ? $"昨日用量 · {mmdd}" : $"{lbl} 用量");
            dispTokens = active.TotalTokens;
            dispCost = active.EstimatedCostUsd;
        }
        else if (_tokenRange == "week")
        {
            TokenHeaderText.Text = "近 7 天用量";
            dispTokens = summary.Total7dTokens;
            dispCost = summary.Total7dCostUsd;
        }
        else if (_tokenRange == "month")
        {
            TokenHeaderText.Text = "本月累计";
            dispTokens = summary.TotalMonthTokens;
            dispCost = summary.TotalMonthCostUsd;
        }
        else
        {
            TokenHeaderText.Text = "今日用量";
            dispTokens = today.TotalTokens;
            dispCost = today.EstimatedCostUsd;
        }

        if ((_tokenRange == "today" || isInspectingBar) && active.CacheHitRate is int hit && active.InputTokens > 0)
        {
            CacheRateText.Text = $"缓存 {hit}%";
            CacheRateBadge.Visibility = Visibility.Visible;
        }
        else
        {
            CacheRateBadge.Visibility = Visibility.Collapsed;
        }

        TokenCountText.Text = TokenStatsService.FormatTokens(dispTokens);
        TokenUsdText.Text = $"≈ {TokenStatsService.FormatUsd(dispCost)}";
        TokenCnyText.Text = $"({TokenStatsService.FormatCny(dispCost)})";

        // 7-day interactive bar chart (square-root scaling)
        TokenBarChartGrid.Children.Clear();
        TokenBarChartGrid.ColumnDefinitions.Clear();
        var chrono = summary.Days7.AsEnumerable().Reverse().ToList();
        var maxTok = Math.Max(1L, summary.MaxDailyTokens7d);
        var accentBrush = DeckBrush("AccentFillColorDefaultBrush");
        var mutedBrush = DeckBrush("ControlStrongFillColorDefaultBrush");

        for (int i = 0; i < chrono.Count; i++)
        {
            var day = chrono[i];
            TokenBarChartGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var isSelected = isInspectingBar ? (day.DayKey == active.DayKey) : (day.DayKey == today.DayKey);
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
                FontSize = 11,
                HorizontalAlignment = HorizontalAlignment.Center,
                FontWeight = isSelected ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
                Foreground = DeckBrush(isSelected ? "TextFillColorPrimaryBrush" : "TextFillColorSecondaryBrush")
            });

            var capturedKey = day.DayKey;
            col.PointerEntered += (_, _) => { _hoveredTokenDayKey = capturedKey; RenderTokenStats(); };
            col.PointerExited += (_, _) => { if (_hoveredTokenDayKey == capturedKey) { _hoveredTokenDayKey = null; RenderTokenStats(); } };

            Grid.SetColumn(col, i);
            TokenBarChartGrid.Children.Add(col);
        }

        // Per-model breakdown in 7d / month views
        var activeModels = _tokenRange == "week" ? summary.Models7d.Take(3).ToList()
                         : _tokenRange == "month" ? summary.ModelsMonth.Take(3).ToList()
                         : new List<ModelTokenStat>();
        TokenModelBreakdownPanel.Children.Clear();
        if (activeModels.Count > 0)
        {
            TokenModelBreakdownPanel.Children.Add(new Border
            {
                Height = 1,
                Background = DeckBrush("DividerStrokeColorDefaultBrush")
            });
            var mTotal = Math.Max(1L, activeModels.Sum(m => m.TotalTokens));
            foreach (var m in activeModels)
            {
                var pct = (int)Math.Round((double)m.TotalTokens / mTotal * 100.0);
                var row = new Grid { ColumnSpacing = 6 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });

                var nameTb = new TextBlock { Text = m.DisplayName, FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis };
                Grid.SetColumn(nameTb, 0);
                row.Children.Add(nameTb);

                var pctTb = new TextBlock { Text = $"{pct}%", FontSize = 11, Foreground = DeckBrush("TextFillColorTertiaryBrush") };
                Grid.SetColumn(pctTb, 1);
                row.Children.Add(pctTb);

                var tokTb = new TextBlock { Text = TokenStatsService.FormatTokens(m.TotalTokens), FontSize = 11, HorizontalTextAlignment = TextAlignment.Right, Foreground = DeckBrush("TextFillColorSecondaryBrush") };
                Grid.SetColumn(tokTb, 2);
                row.Children.Add(tokTb);

                var usdTb = new TextBlock { Text = TokenStatsService.FormatUsd(m.EstimatedCostUsd), FontSize = 11, HorizontalTextAlignment = TextAlignment.Right, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = accentBrush };
                Grid.SetColumn(usdTb, 3);
                row.Children.Add(usdTb);

                TokenModelBreakdownPanel.Children.Add(row);
            }
            TokenModelBreakdownPanel.Visibility = Visibility.Visible;
        }
        else
        {
            TokenModelBreakdownPanel.Visibility = Visibility.Collapsed;
        }

        // Expandable 7-day details
        TokenDailyRowsPanel.Children.Clear();
        foreach (var day in summary.Days7)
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

            var bar = new ProgressBar { Minimum = 0, Maximum = maxTok, Value = day.TotalTokens, Height = 4, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(bar, 1);
            row.Children.Add(bar);

            var tLbl = new TextBlock { Text = TokenStatsService.FormatTokens(day.TotalTokens), FontSize = 11, HorizontalTextAlignment = TextAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(tLbl, 2);
            row.Children.Add(tLbl);

            var cLbl = new TextBlock
            {
                Text = TokenStatsService.FormatUsd(day.EstimatedCostUsd),
                FontSize = 11,
                HorizontalTextAlignment = TextAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = isToday ? accentBrush : DeckBrush("TextFillColorSecondaryBrush")
            };
            Grid.SetColumn(cLbl, 3);
            row.Children.Add(cLbl);

            TokenDailyRowsPanel.Children.Add(row);
        }

        Token7dTotalText.Text =
            $"{TokenStatsService.FormatTokens(summary.TotalMonthTokens)} Tokens · ≈ {TokenStatsService.FormatUsd(summary.TotalMonthCostUsd)} ({TokenStatsService.FormatCny(summary.TotalMonthCostUsd)})";
    }

    // MARK: - Unified Insights Tab (用量费用 | 电量趋势)

    private void OnInsightsTabUsageClicked(object sender, RoutedEventArgs e)
    {
        if (_insightsTab == "usage") return;
        _insightsTab = "usage";
        _hoveredQuotaPoint = null;
        _settings.InsightsTab = "usage";
        SettingsStore.Save(_settings);
        ApplyInsightsTabUI();
    }

    private void OnInsightsTabQuotaClicked(object sender, RoutedEventArgs e)
    {
        if (_insightsTab == "quota") return;
        _insightsTab = "quota";
        _hoveredTokenDayKey = null;
        _settings.InsightsTab = "quota";
        SettingsStore.Save(_settings);
        ApplyInsightsTabUI();
        DrawQuotaCanvas();
    }

    private void ApplyInsightsTabUI()
    {
        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        bool isUsage = _insightsTab == "usage";
        InsightsTabUsageBtn.Style = isUsage ? accentStyle : null;
        InsightsTabQuotaBtn.Style = isUsage ? null : accentStyle;

        UsageRangeControls.Visibility = isUsage ? Visibility.Visible : Visibility.Collapsed;
        QuotaRangeControls.Visibility = isUsage ? Visibility.Collapsed : Visibility.Visible;
        UsageTabPanel.Visibility = isUsage ? Visibility.Visible : Visibility.Collapsed;
        QuotaTabPanel.Visibility = isUsage ? Visibility.Collapsed : Visibility.Visible;
    }

    // MARK: - Quota trend curve (24H / 7D)

    private async Task LoadQuotaHistoryAsync()
    {
        var snap = _accounts.ToList();
        var samples = await Task.Run(() => QuotaHistoryService.LoadMergedSamples(accounts: snap));
        _quotaSamples = samples;
        RenderQuotaTrend();
    }

    private void OnQuotaRange24hClicked(object sender, RoutedEventArgs e) { _quotaRange = QuotaTrendRange.Hours24; _hoveredQuotaPoint = null; RenderQuotaTrend(); }
    private void OnQuotaRange7dClicked(object sender, RoutedEventArgs e) { _quotaRange = QuotaTrendRange.Days7; _hoveredQuotaPoint = null; RenderQuotaTrend(); }
    private void OnQuotaMetric5hClicked(object sender, RoutedEventArgs e) { _quotaMetric = QuotaWindowMetric.FiveHour; _hoveredQuotaPoint = null; RenderQuotaTrend(); }
    private void OnQuotaMetricWeekClicked(object sender, RoutedEventArgs e) { _quotaMetric = QuotaWindowMetric.Weekly; _hoveredQuotaPoint = null; RenderQuotaTrend(); }
    private void OnQuotaChartSizeChanged(object sender, SizeChangedEventArgs e) => DrawQuotaCanvas();

    private void OnQuotaChartPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (_currentQuotaSeries is null || _currentQuotaSeries.IsEmpty) return;
        var w = QuotaChartCanvas.ActualWidth;
        if (w <= 10) return;
        var pos = e.GetCurrentPoint(QuotaChartCanvas).Position;
        var span = Math.Max(1.0, _currentQuotaSeries.EndAt - _currentQuotaSeries.StartAt);
        var targetTs = _currentQuotaSeries.StartAt + Math.Clamp(pos.X / w, 0.0, 1.0) * span;
        var snapTolerance = (10.0 / w) * span;
        var nearest = _currentQuotaSeries.NearestPoint(targetTs, snapTolerance);
        if (_hoveredQuotaPoint != nearest)
        {
            _hoveredQuotaPoint = nearest;
            RenderQuotaHeaderAndCanvas();
        }
    }

    private void OnQuotaChartPointerExited(object sender, PointerRoutedEventArgs e)
    {
        if (_hoveredQuotaPoint is not null)
        {
            _hoveredQuotaPoint = null;
            RenderQuotaHeaderAndCanvas();
        }
    }

    private List<double> GetKnownGlobalResetTimestamps()
    {
        var list = _tiboHistory.Select(e => (double)e.Date.ToUnixTimeSeconds()).ToList();
        if (_tiboStatus?.LastResetAt is DateTimeOffset lastAt)
        {
            double ts = lastAt.ToUnixTimeSeconds();
            if (!list.Any(t => Math.Abs(t - ts) < 60))
                list.Add(ts);
        }
        list.Sort();
        return list;
    }

    private void RenderQuotaTrend()
    {
        var activeKey = EffectiveActiveAccount?.UniqueId;
        var available = QuotaHistoryService.AvailableMetrics(_quotaSamples, _quotaRange, accountKey: activeKey);
        var effectiveMetric = available.Contains(_quotaMetric)
            ? _quotaMetric
            : (available.Count > 0 ? available[0] : QuotaWindowMetric.Weekly);
        _quotaMetric = effectiveMetric;

        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        QuotaRange24hBtn.Style = _quotaRange == QuotaTrendRange.Hours24 ? accentStyle : null;
        QuotaRange7dBtn.Style = _quotaRange == QuotaTrendRange.Days7 ? accentStyle : null;

        QuotaMetric5hBtn.Visibility = available.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        QuotaMetricWeekBtn.Visibility = available.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        QuotaMetric5hBtn.Style = effectiveMetric == QuotaWindowMetric.FiveHour ? accentStyle : null;
        QuotaMetricWeekBtn.Style = effectiveMetric == QuotaWindowMetric.Weekly ? accentStyle : null;

        _currentQuotaSeries = QuotaHistoryService.BuildSeries(
            _quotaSamples,
            _quotaRange,
            effectiveMetric,
            knownResetTimestamps: GetKnownGlobalResetTimestamps(),
            accountKey: activeKey);
        if (_currentQuotaSeries.IsEmpty)
        {
            QuotaEmptyText.Text = "正在持续记录额度变化，稍后将生成趋势曲线";
            QuotaEmptyText.Visibility = Visibility.Visible;
            QuotaChartContainer.Visibility = Visibility.Collapsed;
            QuotaSummaryRow.Visibility = Visibility.Collapsed;
            QuotaMinBadge.Visibility = Visibility.Collapsed;
            QuotaTrendTitleText.Text = "电量趋势";
            return;
        }

        QuotaEmptyText.Visibility = Visibility.Collapsed;
        QuotaChartContainer.Visibility = Visibility.Visible;
        QuotaSummaryRow.Visibility = Visibility.Visible;

        string FmtAxis(double ts)
        {
            var dt = DateTimeOffset.FromUnixTimeSeconds((long)ts);
            return _quotaRange == QuotaTrendRange.Hours24 ? AppFormat.Time(dt) : TokenStatsService.ShortDayLabel(TokenStatsService.DayKey(dt));
        }
        QuotaAxisStart.Text = FmtAxis(_currentQuotaSeries.StartAt);
        QuotaAxisMid.Text = FmtAxis((_currentQuotaSeries.StartAt + _currentQuotaSeries.EndAt) / 2.0);
        QuotaAxisEnd.Text = _quotaRange == QuotaTrendRange.Hours24 ? "现在" : "今天";

        if (_currentQuotaSeries.MinPoint is QuotaChartPoint minPt)
        {
            var minTime = _quotaRange == QuotaTrendRange.Hours24
                ? AppFormat.Time(DateTimeOffset.FromUnixTimeSeconds((long)minPt.Timestamp))
                : AppFormat.ShortResetDate(minPt.Timestamp);
            QuotaSummaryLeft.Text = minPt.Remaining == 0 ? $"● 曾触底 0% ({minTime})" : $"● 最低 {minPt.Remaining}% ({minTime})";
            QuotaMinBadgeText.Text = $"最低 {minPt.Remaining}%";
            QuotaMinBadge.Visibility = Visibility.Visible;
        }
        else
        {
            QuotaSummaryLeft.Text = "";
            QuotaMinBadge.Visibility = Visibility.Collapsed;
        }

        if (_currentQuotaSeries.Resets.Count > 0)
        {
            var latestReset = _currentQuotaSeries.Resets[^1];
            var rTime = _quotaRange == QuotaTrendRange.Hours24
                ? AppFormat.Time(DateTimeOffset.FromUnixTimeSeconds((long)latestReset.Timestamp))
                : AppFormat.ShortResetDate(latestReset.Timestamp);
            QuotaSummaryRight.Text = _currentQuotaSeries.Resets.Count > 1
                ? $"⚡ 重置 {_currentQuotaSeries.Resets.Count} 次（最近 {rTime}）"
                : $"⚡ {rTime} 回满 {latestReset.ToRemaining}%";
            var obsStr = latestReset.ObservedAt is double obsTs
                ? (_quotaRange == QuotaTrendRange.Hours24
                    ? AppFormat.Time(DateTimeOffset.FromUnixTimeSeconds((long)obsTs))
                    : AppFormat.ShortResetDate(obsTs))
                : null;
            var tip = latestReset.Source switch
            {
                QuotaResetSource.TiboGlobal => obsStr is not null
                    ? $"已按 Tibo 官方全员重置时间（{rTime}）校准；电脑唤醒后于 {obsStr} 首次观测"
                    : $"已按 Tibo 官方全员重置时间（{rTime}）校准",
                QuotaResetSource.ScheduledWindow => obsStr is not null
                    ? $"已按官方周期重置时间（{rTime}）校准；电脑唤醒后于 {obsStr} 首次观测"
                    : $"已按官方周期重置时间（{rTime}）校准",
                _ => $"实时观测到额度回满 {latestReset.ToRemaining}%（{rTime}）"
            };
            ToolTipService.SetToolTip(QuotaSummaryRight, tip);
        }
        else
        {
            QuotaSummaryRight.Text = effectiveMetric == QuotaWindowMetric.FiveHour ? "5 小时窗口" : "周额度";
            ToolTipService.SetToolTip(QuotaSummaryRight, null);
        }

        RenderQuotaHeaderAndCanvas();
    }

    private void RenderQuotaHeaderAndCanvas()
    {
        if (_hoveredQuotaPoint is QuotaChartPoint pt)
        {
            var timeStr = _quotaRange == QuotaTrendRange.Hours24
                ? AppFormat.Time(DateTimeOffset.FromUnixTimeSeconds((long)pt.Timestamp))
                : AppFormat.ShortResetDate(pt.Timestamp);
            QuotaTrendTitleText.Text = $"{timeStr} · 剩余 {pt.Remaining}%";
        }
        else
        {
            var rangeLabel = _quotaRange == QuotaTrendRange.Hours24 ? "过去 24 小时" : "过去 7 天";
            var metricLabel = _quotaMetric == QuotaWindowMetric.FiveHour ? "5h" : "周额度";
            var activeAcc = EffectiveActiveAccount;
            var accPrefix = (_accounts.Count > 1 && activeAcc is not null) ? $"{activeAcc.DisplayName} · " : "";
            QuotaTrendTitleText.Text = $"{rangeLabel} · {accPrefix}{metricLabel}";
        }
        DrawQuotaCanvas();
    }

    private void DrawQuotaCanvas()
    {
        QuotaChartCanvas.Children.Clear();
        if (_currentQuotaSeries is null || _currentQuotaSeries.IsEmpty) return;

        double w = QuotaChartCanvas.ActualWidth;
        double h = QuotaChartCanvas.ActualHeight;
        if (w <= 10 || h <= 10) return;

        double topPad = 4;
        double plotH = Math.Max(10, h - 8);
        double span = Math.Max(1.0, _currentQuotaSeries.EndAt - _currentQuotaSeries.StartAt);
        double XFor(double ts) => Math.Clamp((ts - _currentQuotaSeries.StartAt) / span, 0.0, 1.0) * w;
        double YFor(int rem) => topPad + (1.0 - Math.Clamp(rem / 100.0, 0.0, 1.0)) * plotH;

        var gridBrush = DeckBrush("DividerStrokeColorDefaultBrush");
        foreach (var level in new[] { 100, 50, 0 })
        {
            var y = YFor(level);
            QuotaChartCanvas.Children.Add(new Line
            {
                X1 = 0, X2 = w, Y1 = y, Y2 = y,
                Stroke = gridBrush,
                StrokeThickness = 0.7,
                StrokeDashArray = level == 0 ? null : new DoubleCollection { 3, 3 }
            });
        }

        var trendBrush = Ink;
        Color Tint(byte alpha) => Color.FromArgb(alpha, Ink.Color.R, Ink.Color.G, Ink.Color.B);
        var fillBrush = new LinearGradientBrush
        {
            StartPoint = new Point(0, 0),
            EndPoint = new Point(0, 1),
            GradientStops =
            {
                new GradientStop { Color = Tint(64), Offset = 0 },
                new GradientStop { Color = Tint(6), Offset = 1 }
            }
        };

        foreach (var jump in _currentQuotaSeries.Resets)
        {
            var rx = XFor(jump.Timestamp);
            QuotaChartCanvas.Children.Add(new Line
            {
                X1 = rx, X2 = rx, Y1 = YFor(100), Y2 = YFor(0),
                Stroke = new SolidColorBrush(Tint(90)),
                StrokeThickness = 1,
                StrokeDashArray = new DoubleCollection { 2, 2 }
            });
        }

        if (_currentQuotaSeries.Points.Count >= 2)
        {
            var coords = new List<Point>(_currentQuotaSeries.Points.Count * 2);
            for (int i = 0; i < _currentQuotaSeries.Points.Count; i++)
            {
                var pt = _currentQuotaSeries.Points[i];
                var cur = new Point(XFor(pt.Timestamp), YFor(pt.Remaining));
                if (i > 0)
                {
                    var prev = _currentQuotaSeries.Points[i - 1];
                    if (_currentQuotaSeries.ShouldStepBefore(prev, pt))
                    {
                        coords.Add(new Point(cur.X, YFor(prev.Remaining)));
                    }
                }
                coords.Add(cur);
            }

            var area = new Polygon { Fill = fillBrush };
            var line = new Polyline { Stroke = trendBrush, StrokeThickness = 1.8 };
            area.Points.Add(new Point(coords[0].X, YFor(0)));
            foreach (var p in coords)
            {
                area.Points.Add(p);
                line.Points.Add(p);
            }
            area.Points.Add(new Point(coords[^1].X, YFor(0)));
            QuotaChartCanvas.Children.Add(area);
            QuotaChartCanvas.Children.Add(line);
        }

        foreach (var jump in _currentQuotaSeries.Resets)
        {
            var rx = XFor(jump.Timestamp);
            var peakDot = new Ellipse
            {
                Width = 6, Height = 6,
                Fill = trendBrush,
                Stroke = DeckBrush("DeckCanvas"),
                StrokeThickness = 1
            };
            Canvas.SetLeft(peakDot, rx - 3);
            Canvas.SetTop(peakDot, YFor(jump.ToRemaining) - 3);
            QuotaChartCanvas.Children.Add(peakDot);
        }

        if (_currentQuotaSeries.MinPoint is QuotaChartPoint minPt)
        {
            var dot = new Ellipse
            {
                Width = 6, Height = 6,
                Fill = DeckBrush("DeckCanvas"),
                Stroke = Ink,
                StrokeThickness = minPt.Remaining <= 15 ? 2.5 : 1.5
            };
            Canvas.SetLeft(dot, XFor(minPt.Timestamp) - 3);
            Canvas.SetTop(dot, YFor(minPt.Remaining) - 3);
            QuotaChartCanvas.Children.Add(dot);
        }

        if (_hoveredQuotaPoint is QuotaChartPoint hp)
        {
            var hx = XFor(hp.Timestamp);
            var hy = YFor(hp.Remaining);
            QuotaChartCanvas.Children.Add(new Line
            {
                X1 = hx, X2 = hx, Y1 = topPad, Y2 = topPad + plotH,
                Stroke = DeckBrush("TextFillColorSecondaryBrush"),
                StrokeThickness = 0.9
            });
            var dot = new Ellipse { Width = 7, Height = 7, Fill = trendBrush };
            Canvas.SetLeft(dot, hx - 3.5);
            Canvas.SetTop(dot, hy - 3.5);
            QuotaChartCanvas.Children.Add(dot);
        }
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
            // Tibo 官方重置时间线更新后，立刻重算电量趋势以校准休眠期间的回满时刻
            if (_quotaSamples.Count > 0) RenderQuotaTrend();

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
                Background = DeckBrush("DividerStrokeColorDefaultBrush")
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
                    FontSize = 11,
                    HorizontalAlignment = HorizontalAlignment.Right,
                    VerticalAlignment = VerticalAlignment.Center,
                    Foreground = DeckBrush("TextFillColorSecondaryBrush")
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

    // MARK: - Seamless No-Restart Mode & Safe Auto-Relay (Anti-Ban Guardrails)

    private bool _showMoreSettings;
    private bool _isShowingDialog;
    private string? _autoRelayStatusNote;

    private async Task<ContentDialogResult?> ShowDialogSafeAsync(ContentDialog dialog)
    {
        if (_isShowingDialog || Content?.XamlRoot is null) return null;
        _isShowingDialog = true;
        try
        {
            dialog.XamlRoot = Content.XamlRoot;
            dialog.RequestedTheme = RootGrid.ActualTheme;
            return await dialog.ShowAsync();
        }
        finally
        {
            _isShowingDialog = false;
        }
    }

    private void OnToggleMoreSettingsClicked(object sender, RoutedEventArgs e)
    {
        _showMoreSettings = !_showMoreSettings;
        MoreSettingsPanel.Visibility = _showMoreSettings ? Visibility.Visible : Visibility.Collapsed;
        ToggleMoreSettingsBtn.Content = _showMoreSettings ? "收起更多设置 ⌃" : "更多设置（CLI 与自动更新） ⌄";
    }

    private void TogglePreferredAccount(AccountInfo acc)
    {
        if (_settings.PreferredAccountKey == acc.UniqueId)
        {
            _settings.PreferredAccountKey = null;
            ShowBanner($"已取消 {acc.DisplayName} 的优先消耗标记");
        }
        else
        {
            _settings.PreferredAccountKey = acc.UniqueId;
            _settings.AutoRelayStrategy = SeamlessSwitchEngine.StrategyKey(AutoRelayStrategy.PriorityOrder);
            ShowBanner($"已设 {acc.DisplayName} 为优先消耗（顺位优先）");
        }
        SettingsStore.Save(_settings);
        RefreshSeamlessUI();
        RenderAccountCardsOnly();
        CheckAutoRelayIfNeeded();
    }

    private void OnStrategyResetFirstClicked(object sender, RoutedEventArgs e) => SetAutoRelayStrategy(AutoRelayStrategy.ResetFirst);
    private void OnStrategyPriorityClicked(object sender, RoutedEventArgs e) => SetAutoRelayStrategy(AutoRelayStrategy.PriorityOrder);
    private void OnStrategyDepletedClicked(object sender, RoutedEventArgs e) => SetAutoRelayStrategy(AutoRelayStrategy.DepletedOnly);

    private void SetAutoRelayStrategy(AutoRelayStrategy strategy)
    {
        _settings.AutoRelayStrategy = SeamlessSwitchEngine.StrategyKey(strategy);
        _autoRelayStatusNote = null;
        SettingsStore.Save(_settings);
        RefreshSeamlessUI();
        CheckAutoRelayIfNeeded();
    }

    private void RefreshSeamlessUI()
    {
        bool enabled = _settings.SeamlessModeEnabled;
        bool attached = enabled && _seamlessEngine.IsDesktopAttachedToSeamless();
        var strategy = SeamlessSwitchEngine.ParseStrategy(_settings.AutoRelayStrategy);
        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];

        SeamlessStrategyRow.Visibility = enabled ? Visibility.Visible : Visibility.Collapsed;
        StrategyResetFirstBtn.Style = strategy == AutoRelayStrategy.ResetFirst ? accentStyle : null;
        StrategyPriorityBtn.Style = strategy == AutoRelayStrategy.PriorityOrder ? accentStyle : null;
        StrategyDepletedBtn.Style = strategy == AutoRelayStrategy.DepletedOnly ? accentStyle : null;

        var strategyHint = strategy switch
        {
            AutoRelayStrategy.PriorityOrder => "用完(0%)自动切 · 空闲优先消耗指定主力号",
            AutoRelayStrategy.DepletedOnly => "当前账号用完(0%)时自动无感切至健康备用号",
            _ => "用完(0%)自动切 · 空闲优先消耗最快重置号"
        };

        SeamlessStatusRow.Visibility = enabled ? Visibility.Visible : Visibility.Collapsed;
        SeamlessSubtitleText.Text = attached
            ? $"已生效 · {strategyHint}"
            : "首次开启将重启一次 Codex，之后零重启并自动调度";
        SeamlessStatusText.Text = _autoRelayStatusNote
            ?? (attached
                ? $"已接入 127.0.0.1:{_seamlessEngine.Port} · 防风控限频守护中"
                : "未连接桌面端 · 点击右侧接入（会重启一次 Codex）");
        SeamlessLaunchBtn.Visibility = (enabled && !attached) ? Visibility.Visible : Visibility.Collapsed;

        if (_usageMode == UsageMode.Desktop)
        {
            PrimaryLaunchButton.Content = enabled ? (attached ? "⚡ 无感运行中" : "⚡ 无感启动桌面") : "打开桌面端";
        }
    }

    private async void OnSeamlessToggled(object sender, RoutedEventArgs e)
    {
        if (_suppressToggleEvents) return;
        if (!SeamlessToggle.IsOn)
        {
            _settings.SeamlessModeEnabled = false;
            _settings.AutoRelayEnabled = false;
            _autoRelayStatusNote = null;
            SettingsStore.Save(_settings);
            _seamlessEngine.StopServer();
            RefreshSeamlessUI();
            ShowBanner("已关闭免重启无感切号与自动接力");
            return;
        }

        // 仅当桌面端已在运行且未接入无感通道时才弹窗确认；未运行时直接冷启动无打扰
        if (SeamlessSwitchEngine.IsDesktopAppRunning() && !_seamlessEngine.IsDesktopAttachedToSeamless())
        {
            var dialog = new ContentDialog
            {
                Title = "开启免重启无感切号需要重启一次 Codex",
                Content = "首次接入本地无感通道会重启一次当前运行中的 ChatGPT / Codex 桌面端（如有正在运行的任务请先等待完成）。\n\n接入完成后：\n• 以后每次切换账号都将零重启客户端、不关窗口直接生效\n• 额度 ≤5% 且任务空闲时自动安全接力切号（内置冷却限频防风控）",
                PrimaryButtonText = "立即重启并接入",
                CloseButtonText = "暂不开启"
            };
            var result = await ShowDialogSafeAsync(dialog);
            if (result != ContentDialogResult.Primary)
            {
                _suppressToggleEvents = true;
                SeamlessToggle.IsOn = false;
                _suppressToggleEvents = false;
                return;
            }
        }

        _settings.SeamlessModeEnabled = true;
        _settings.AutoRelayEnabled = true;
        SettingsStore.Save(_settings);
        await ActivateSeamlessChannelAsync();
    }

    private async void OnSeamlessLaunchClicked(object sender, RoutedEventArgs e) =>
        await PromptAndActivateSeamlessAsync();

    private async Task PromptAndActivateSeamlessAsync()
    {
        if (!SeamlessSwitchEngine.IsDesktopAppRunning())
        {
            await ActivateSeamlessChannelAsync();
            return;
        }
        var dialog = new ContentDialog
        {
            Title = "当前 Codex 正在普通模式下运行",
            Content = "接入无感通道需要重启一次当前运行中的 Codex 桌面端（若当前有正在生成的任务，建议先选择「仅切到窗口」等待完成）。",
            PrimaryButtonText = "仅切到窗口",
            SecondaryButtonText = "重启一次并接入"
        };
        var result = await ShowDialogSafeAsync(dialog);
        if (result == ContentDialogResult.Secondary)
        {
            await ActivateSeamlessChannelAsync();
        }
        else if (result == ContentDialogResult.Primary)
        {
            CodexService.OpenDesktopApp();
        }
    }

    private async Task ReconcileSeamlessOnStartupAsync()
    {
        await Task.Run(() => _seamlessEngine.ReconcileExistingServerOnStartup());
        RefreshSeamlessUI();
    }

    private async Task ReconcileOrCleanSeamlessAsync()
    {
        if (_seamlessEngine.IsTransitioningOrInGracePeriod) return;
        var stopped = await Task.Run(() => _seamlessEngine.StopServerIfUnattached());
        if (stopped) RefreshSeamlessUI();
    }

    private async Task ActivateSeamlessChannelAsync()
    {
        try
        {
            SeamlessLaunchBtn.IsEnabled = false;
            ShowBanner("正在启动官方本地 WebSocket 通道并连接桌面端…");
            int port = await Task.Run(() => _seamlessEngine.LaunchDesktopWithSeamlessChannel());
            RefreshSeamlessUI();
            ShowBanner($"⚡ 无感切号与安全自动接力已开启（127.0.0.1:{port}，以后切号不再重启客户端）");
            CheckAutoRelayIfNeeded();
        }
        catch (Exception ex)
        {
            ShowBanner($"启动无感通道失败：{AppFormat.ShortMessage(ex.Message)}");
        }
        finally
        {
            SeamlessLaunchBtn.IsEnabled = true;
            RefreshSeamlessUI();
        }
    }

    private async Task PollLocalExhaustionSignalAsync()
    {
        if (!(_settings.AutoRelayEnabled || _settings.SeamlessModeEnabled) || !_hasLoadedAccountsOnce || !RefreshButton.IsEnabled || _isWakingUp)
            return;
        var snapAccounts = _accounts.ToList();
        var signal = await Task.Run(() => SeamlessSwitchEngine.DetectRecentExhaustionSignal(180, accounts: snapAccounts));
        if (signal is null || signal.DedupKey == _lastHandledExhaustionKey) return;

        var eff = EffectiveActiveAccount;
        int idx = -1;
        if (!string.IsNullOrEmpty(signal.AccountKey))
            idx = _accounts.FindIndex(a => a.UniqueId == signal.AccountKey || a.AccountKey == signal.AccountKey);
        if (idx < 0 && eff is not null)
            idx = _accounts.FindIndex(a => a.UniqueId == eff.UniqueId);
        if (idx < 0) return;
        if (eff is not null && _accounts[idx].UniqueId != eff.UniqueId && !_accounts[idx].Active) return;

        _lastHandledExhaustionKey = signal.DedupKey;
        var old = _accounts[idx];
        bool has5h = old.FiveHourUsedPercent.HasValue;
        _accounts[idx] = old with
        {
            FiveHourUsedPercent = (has5h && signal.HitPrimary) ? 100.0 : old.FiveHourUsedPercent,
            WeeklyUsedPercent = (signal.HitSecondary || (!has5h && signal.HitPrimary)) ? 100.0 : old.WeeklyUsedPercent
        };
        CheckAutoRelayIfNeeded();
    }

    private void CheckAutoRelayIfNeeded()
    {
        bool relayActive = _settings.AutoRelayEnabled || _settings.SeamlessModeEnabled;
        if (!relayActive || !_hasLoadedAccountsOnce || !RefreshButton.IsEnabled || _isWakingUp)
            return;
        bool canSwitchSafely = _usageMode == UsageMode.Cli || (_settings.SeamlessModeEnabled && _seamlessEngine.IsDesktopAttachedToSeamless());
        if (!canSwitchSafely) return;

        bool busy = SeamlessSwitchEngine.IsAnySessionBusy();
        var strategy = SeamlessSwitchEngine.ParseStrategy(_settings.AutoRelayStrategy);
        var decision = SeamlessSwitchEngine.EvaluateAutoRelay(
            enabled: relayActive,
            accounts: _accounts,
            recentRelayTimestamps: _settings.AutoRelayTimestamps,
            sessionBusy: busy,
            strategy: strategy,
            preferredAccountKey: _settings.PreferredAccountKey,
            activeAccountKeyOverride: EffectiveActiveAccount?.UniqueId);

        if (decision.Kind == AutoRelayOutcomeKind.NotNeeded)
        {
            _autoRelayStatusNote = null;
            RefreshSeamlessUI();
            return;
        }
        if (decision.Kind == AutoRelayOutcomeKind.Blocked)
        {
            _autoRelayStatusNote = decision.Reason;
            RefreshSeamlessUI();
            return;
        }
        if (decision.Kind == AutoRelayOutcomeKind.ShouldRelay && decision.Target is AccountInfo target)
        {
            double nowTs = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            _settings.AutoRelayTimestamps.Add(nowTs);
            _settings.AutoRelayTimestamps = _settings.AutoRelayTimestamps.Where(t => nowTs - t < 86400).ToList();
            SettingsStore.Save(_settings);
            _autoRelayStatusNote = $"{AppFormat.Time(DateTimeOffset.Now)} 已自动安全接力 → {target.DisplayName}";
            RefreshSeamlessUI();
            _ = LoadAccountsAsync(refreshApi: true, target: target);
        }
    }

    // MARK: - Daily Scheduled Auto Wake-Up

    private void InitWakeUpControls()
    {
        WakeUpToggle.IsOn = _settings.DailyWakeUpEnabled;
        WakeUpTimeCombo.Items.Clear();
        string target = $"{Math.Clamp(_settings.DailyWakeUpHour, 0, 23):D2}:{Math.Clamp(_settings.DailyWakeUpMinute, 0, 59):D2}";
        int selectedIdx = 16; // 默认 08:00
        int idx = 0;
        for (int h = 0; h < 24; h++)
        {
            foreach (var m in new[] { 0, 30 })
            {
                var label = $"{h:D2}:{m:D2}";
                WakeUpTimeCombo.Items.Add(label);
                if (label == target) selectedIdx = idx;
                idx++;
            }
        }
        WakeUpTimeCombo.SelectedIndex = selectedIdx;
    }

    private void RefreshWakeUpUI()
    {
        var enabled = _settings.DailyWakeUpEnabled;
        var h = Math.Clamp(_settings.DailyWakeUpHour, 0, 23);
        var m = Math.Clamp(_settings.DailyWakeUpMinute, 0, 59);
        var hhmm = $"{h:D2}:{m:D2}";
        var nextLabel = WakeUpService.NextScheduleLabel(h, m, _settings.DailyWakeUpLastDayKey);
        var scope = WakeUpService.ParseScope(_settings.DailyWakeUpScope);

        WakeUpConfigPanel.Visibility = enabled ? Visibility.Visible : Visibility.Collapsed;
        WakeUpSubtitleText.Text = enabled
            ? $"每天 {hhmm} 轻触额度 · 下次 {nextLabel}"
            : "定时轻触额度，提前启动 5h 刷新倒计时";

        var accentStyle = (Style)Application.Current.Resources["AccentButtonStyle"];
        WakeUpScopeActiveBtn.Style = scope == WakeUpTargetScope.ActiveOnly ? accentStyle : null;
        WakeUpScopeAllBtn.Style = scope == WakeUpTargetScope.AllAccounts ? accentStyle : null;

        WakeUpNowBtn.IsEnabled = !_isWakingUp && _accounts.Count > 0;
        WakeUpNowBtn.Content = _isWakingUp ? "唤醒中…" : "⚡ 立即唤醒";

        if (!string.IsNullOrWhiteSpace(_settings.DailyWakeUpLastStatus))
        {
            WakeUpLastStatusText.Text = $"最近记录：{_settings.DailyWakeUpLastStatus}";
            WakeUpLastStatusText.Visibility = Visibility.Visible;
        }
        else
        {
            WakeUpLastStatusText.Visibility = Visibility.Collapsed;
        }

        HeaderWakeUpIcon.Foreground = enabled
            ? Ink
            : MutedInk;
        ToolTipService.SetToolTip(HeaderWakeUpBtn, enabled
            ? $"每日自动唤醒已开启（{hhmm} · 下次 {nextLabel}）"
            : "每日自动唤醒（未开启）· 点击前往设置");
    }

    private void OnWakeUpToggled(object sender, RoutedEventArgs e)
    {
        if (_suppressToggleEvents) return;
        _settings.DailyWakeUpEnabled = WakeUpToggle.IsOn;
        if (_settings.DailyWakeUpEnabled)
        {
            // 若今天默认/当前设定时刻已过，刚打开开关时不立刻误触唤醒，顺延至明天（用户可自由改时间或点「立即唤醒」）
            var now = DateTimeOffset.Now;
            var scheduled = new DateTimeOffset(now.Year, now.Month, now.Day,
                Math.Clamp(_settings.DailyWakeUpHour, 0, 23),
                Math.Clamp(_settings.DailyWakeUpMinute, 0, 59), 0, now.Offset);
            if (now >= scheduled)
                _settings.DailyWakeUpLastDayKey = TokenStatsService.DayKey(now);
        }
        SettingsStore.Save(_settings);
        RefreshWakeUpUI();
    }

    private void OnWakeUpTimeChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressToggleEvents) return;
        if (WakeUpTimeCombo.SelectedItem is not string label) return;
        var parts = label.Split(':');
        if (parts.Length != 2 || !int.TryParse(parts[0], out int h) || !int.TryParse(parts[1], out int m)) return;
        _settings.DailyWakeUpHour = Math.Clamp(h, 0, 23);
        _settings.DailyWakeUpMinute = Math.Clamp(m, 0, 59);
        var now = DateTimeOffset.Now;
        var scheduled = new DateTimeOffset(now.Year, now.Month, now.Day, _settings.DailyWakeUpHour, _settings.DailyWakeUpMinute, 0, now.Offset);
        if (scheduled > now && _settings.DailyWakeUpLastDayKey == TokenStatsService.DayKey(now))
            _settings.DailyWakeUpLastDayKey = null;
        SettingsStore.Save(_settings);
        RefreshWakeUpUI();
    }

    private void OnWakeUpScopeActiveClicked(object sender, RoutedEventArgs e)
    {
        _settings.DailyWakeUpScope = "active";
        SettingsStore.Save(_settings);
        RefreshWakeUpUI();
    }

    private void OnWakeUpScopeAllClicked(object sender, RoutedEventArgs e)
    {
        _settings.DailyWakeUpScope = "all";
        SettingsStore.Save(_settings);
        RefreshWakeUpUI();
    }

    private void OnWakeUpNowClicked(object sender, RoutedEventArgs e) => _ = RunWakeUpAsync(userInitiated: true);

    private void CheckScheduledWakeUp()
    {
        if (!_hasLoadedAccountsOnce || _accounts.Count == 0 || _isWakingUp) return;
        if (!WakeUpService.ShouldTriggerScheduledWakeUp(
                _settings.DailyWakeUpEnabled,
                _settings.DailyWakeUpHour,
                _settings.DailyWakeUpMinute,
                _settings.DailyWakeUpLastDayKey))
            return;
        _ = RunWakeUpAsync(userInitiated: false);
    }

    private async Task RunWakeUpAsync(bool userInitiated)
    {
        if (_isWakingUp || _accounts.Count == 0) return;
        _isWakingUp = true;
        var todayKey = TokenStatsService.DayKey(DateTimeOffset.Now);
        if (!userInitiated)
        {
            _settings.DailyWakeUpLastDayKey = todayKey;
            SettingsStore.Save(_settings);
        }
        RefreshWakeUpUI();

        try
        {
            var scope = WakeUpService.ParseScope(_settings.DailyWakeUpScope);
            var snapshot = _accounts.ToList();
            var result = await WakeUpService.RunWakeUpBatchAsync(snapshot, scope, skipIfAlreadyActive: !userInitiated);

            var statusSummary = $"{AppFormat.Time(result.TriggeredAt)} {result.ShortSummary}";
            _settings.DailyWakeUpLastStatus = statusSummary;
            SettingsStore.Save(_settings);

            if (result.FailedCount > 0 && result.SucceededCount == 0 && result.SkippedCount == 0)
            {
                var err = result.Outcomes.FirstOrDefault(o => o.ErrorMessage is not null)?.ErrorMessage ?? "唤醒失败";
                ShowBanner($"自动唤醒失败：{err}");
            }
            else
            {
                var prefix = userInitiated ? "已手动唤醒" : "今日自动唤醒完成";
                ShowBanner($"⚡ {prefix}：{result.ShortSummary}，记得优先把本轮额度用掉");
            }

            if (result.SucceededCount > 0)
            {
                await Task.Delay(1200);
                await LoadAccountsAsync(refreshApi: true);
            }
        }
        finally
        {
            _isWakingUp = false;
            RefreshWakeUpUI();
        }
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
