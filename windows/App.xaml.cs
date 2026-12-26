using CodexDeck.Services;
using Microsoft.UI.Xaml;

namespace CodexDeck;

public partial class App : Application
{
    private Window? _window;

    public App()
    {
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        // 若上次运行已在后台静默预下载并校验好新版本，启动第一时间自动应用更新并重启。
        if (UpdateService.ApplyPendingUpdateOnLaunchIfNeeded())
        {
            Exit();
            return;
        }

        _window = new MainWindow();
        _window.Activate();
    }
}
