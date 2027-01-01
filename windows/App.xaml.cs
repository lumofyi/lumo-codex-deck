using CodexDeck.Services;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace CodexDeck;

public partial class App : Application
{
    private MainWindow? _window;

    public App()
    {
        InitializeComponent();
    }

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        var instance = AppInstance.FindOrRegisterForKey("LumoCodexDeck.Main");
        var background = Environment.GetCommandLineArgs().Skip(1).Contains(SettingsStore.BackgroundArgument);
        if (!instance.IsCurrent)
        {
            if (!background)
                await instance.RedirectActivationToAsync(AppInstance.GetCurrent().GetActivatedEventArgs());
            Exit();
            return;
        }

        var dispatcher = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        instance.Activated += (_, _) => dispatcher.TryEnqueue(() => _window?.ShowMainWindow());

        // 若上次运行已在后台静默预下载并校验好新版本，启动第一时间自动应用更新并重启。
        if (!background && UpdateService.ApplyPendingUpdateOnLaunchIfNeeded())
        {
            Exit();
            return;
        }

        _window = new MainWindow();
        if (background) _window.StartInTray();
        else _window.ShowMainWindow();
    }
}
