using CodexDeck.Services;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Graphics;

namespace CodexDeck;

public sealed partial class MainWindow : Window
{
    private UpdateManifest.PlatformAsset? _pendingAsset;

    public MainWindow()
    {
        InitializeComponent();

        // 设置符合 Fluent 2 面板尺寸的紧凑窗口
        AppWindow.Resize(new SizeInt32(420, 620));
        ExtendsContentIntoTitleBar = true;

        VersionText.Text = $"版本 v{UpdateService.CurrentVersion}";
        _ = LoadAccountsAsync(refreshApi: false);
        _ = CheckUpdatesAsync(userInitiated: false);
    }

    private async void OnRefreshClicked(object sender, RoutedEventArgs e)
    {
        await LoadAccountsAsync(refreshApi: true);
    }

    private async void OnCheckUpdateClicked(object sender, RoutedEventArgs e)
    {
        if (!CheckUpdateButton.IsEnabled) return;
        CheckUpdateButton.IsEnabled = false;
        try
        {
            if (_pendingAsset is not null)
            {
                UpdateStatusText.Text = "正在下载并校验更新…";
                try
                {
                    var path = await UpdateService.DownloadAndVerifyAsync(_pendingAsset);
                    UpdateStatusText.Text = "已校验完成，正在打开安装包所在目录…";
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
                    {
                        FileName = "explorer.exe",
                        Arguments = $"/select,\"{path}\"",
                        UseShellExecute = true
                    });
                }
                catch (Exception ex)
                {
                    UpdateStatusText.Text = $"更新失败：{ex.Message}";
                }
                return;
            }
            await CheckUpdatesAsync(userInitiated: true);
        }
        finally
        {
            CheckUpdateButton.IsEnabled = true;
        }
    }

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
                await CodexService.SwitchAccountAsync(string.IsNullOrWhiteSpace(target.Alias) ? target.Email : target.Alias);
            var accounts = await CodexService.FetchAccountsAsync(refreshApi);
            AccountsPanel.Children.Clear();
            foreach (var acc in accounts)
            {
                var card = BuildAccountCard(acc);
                AccountsPanel.Children.Add(card);
            }
            StatusText.Text = target is null ? $"已加载 {accounts.Count} 个账号"
                : target.IsVerifiedActive(accounts) ? $"已切换到 {target.DisplayName}，请手动重启已打开的桌面端"
                : "未能确认目标账号，请刷新核对";
        }
        catch (Exception ex)
        {
            StatusText.Text = target is null ? $"读取失败：{ex.Message}" : $"切换未确认，请刷新核对。{ex.Message}";
        }
        finally
        {
            RefreshButton.IsEnabled = true;
            AccountsPanel.IsHitTestVisible = true;
        }
    }

    private UIElement BuildAccountCard(AccountInfo acc)
    {
        var border = new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(12),
            BorderThickness = new Thickness(1),
            Background = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources[acc.Active ? "AccentFillColorDefaultBrush" : "CardStrokeColorDefaultBrush"]
        };

        var stack = new StackPanel { Spacing = 4 };
        stack.Children.Add(new TextBlock
        {
            Text = $"{acc.DisplayName}  ·  {acc.PlanDisplay}" + (acc.Active ? "  (当前)" : ""),
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"]
        });
        stack.Children.Add(new TextBlock
        {
            Text = acc.Email,
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"]
        });
        var pText = acc.FiveHourRemaining is int p ? $"5h 剩余 {p}%" : "5h 无独立窗口";
        var wText = acc.WeeklyRemaining is int w ? $"周额度剩余 {w}%" : "周额度暂无数据";
        stack.Children.Add(new TextBlock
        {
            Text = $"{pText}   |   {wText}",
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"]
        });

        if (!acc.Active)
        {
            var button = new Button { Content = "切换到此账号" };
            button.Click += async (_, _) => await LoadAccountsAsync(refreshApi: false, target: acc);
            stack.Children.Add(button);
        }
        border.Child = stack;
        return border;
    }

    private async Task CheckUpdatesAsync(bool userInitiated)
    {
        try
        {
            var (available, manifest, asset, configured) = await UpdateService.CheckAsync();
            if (!configured)
            {
                if (userInitiated) UpdateStatusText.Text = "暂未配置更新源";
                return;
            }
            if (available && manifest is not null && asset is not null)
            {
                _pendingAsset = asset;
                var summary = string.IsNullOrWhiteSpace(manifest.ReleaseNotes)
                    ? ""
                    : " · " + manifest.ReleaseNotes.Split('\n')[0].Trim();
                UpdateStatusText.Text = $"发现新版本 v{manifest.Version}{summary}";
                CheckUpdateButton.Content = "下载更新";
            }
            else if (userInitiated)
            {
                UpdateStatusText.Text = $"已是最新版 v{UpdateService.CurrentVersion}";
            }
        }
        catch (Exception ex)
        {
            if (userInitiated) UpdateStatusText.Text = $"检查失败：{ex.Message}";
        }
    }
}
