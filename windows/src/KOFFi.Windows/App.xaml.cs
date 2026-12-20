using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;
using KOFFi.Core.Services;
using KOFFi.Core.State;
using KOFFi.Windows.Services;
using KOFFi.Windows.Views;
using Wpf.Ui.Appearance;

namespace KOFFi.Windows;

public partial class App : Application
{
    public static AppState State { get; private set; } = null!;
    public static WindowsPlatformServices PlatformServices { get; private set; } = null!;

    private SingleInstanceIpc? _ipc;
    private MainWindow? _mainWindow;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        DispatcherUnhandledException += OnDispatcherUnhandledException;
        TaskScheduler.UnobservedTaskException += OnUnobservedTaskException;
        AppDomain.CurrentDomain.UnhandledException += OnDomainUnhandledException;

        // Sync with Windows Light/Dark theme and update frozen semantic palette
        ApplicationThemeManager.Changed += OnApplicationThemeChanged;
        ApplicationThemeManager.ApplySystemTheme();
        ApplySemanticPalette(ApplicationThemeManager.GetAppTheme());

        // Handle native Windows Control Panel / Settings "Uninstall" invocation (--uninstall [--silent])
        if (e.Args.Any(a => string.Equals(a, "--uninstall", StringComparison.OrdinalIgnoreCase)))
        {
            bool silent = e.Args.Any(a => string.Equals(a, "--silent", StringComparison.OrdinalIgnoreCase));
            if (silent)
            {
                var existing = WindowsInstallationService.GetExistingInstalledInfo();
                var installDir = existing?.InstallDir ?? AppContext.BaseDirectory.TrimEnd('\\', '/');
                var appDataDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "KOFFi");
                WindowsInstallationService.PerformSelfUninstall(installDir, appDataDir, removeUserData: false);
                Shutdown();
                return;
            }

            var uninstallWin = new UninstallWindow();
            uninstallWin.Closed += (_, _) => Shutdown();
            uninstallWin.Show();
            return;
        }

        _ipc = new SingleInstanceIpc();
        if (!_ipc.TryAcquirePrimaryInstance())
        {
            SingleInstanceIpc.ForwardArgsToPrimaryInstance(e.Args);
            Shutdown();
            return;
        }

        PlatformServices = new WindowsPlatformServices(Dispatcher);
        State = new AppState(PlatformServices, startBackgroundTasks: true);

        var incomingIpa = e.Args.FirstOrDefault(a =>
            !a.StartsWith('-') &&
            a.EndsWith(".ipa", StringComparison.OrdinalIgnoreCase) &&
            File.Exists(a));

        _ipc.StartListening(ipaPath =>
        {
            Dispatcher.BeginInvoke(() =>
            {
                if (!string.IsNullOrEmpty(ipaPath) && File.Exists(ipaPath))
                {
                    State.OpenIncomingIpa(ipaPath);
                }
                ActivatePrimaryWindow();
            });
        });

        bool needsSetup = ShouldShowSetupWizard();
        if (needsSetup)
        {
            var wizard = new SetupWizardWindow(State, () =>
            {
                ShowMainWindow(incomingIpa);
            });
            wizard.Closed += (_, _) =>
            {
                if (_mainWindow is null)
                {
                    Shutdown();
                }
            };
            wizard.Show();
        }
        else
        {
            ShowMainWindow(incomingIpa);
        }
    }

    private void OnApplicationThemeChanged(ApplicationTheme currentTheme, Color systemAccent)
    {
        Dispatcher.BeginInvoke(() => ApplySemanticPalette(currentTheme));
    }

    private static SolidColorBrush FrozenBrush(Color c)
    {
        var b = new SolidColorBrush(c);
        b.Freeze();
        return b;
    }

    public void ApplySemanticPalette(ApplicationTheme theme)
    {
        bool dark = theme == ApplicationTheme.Dark;
        Resources["KoffiSuccessBrush"] = FrozenBrush(dark ? Color.FromRgb(0x4A, 0xDE, 0x80) : Color.FromRgb(0x15, 0x80, 0x3D));
        Resources["KoffiSuccessBgBrush"] = FrozenBrush(dark ? Color.FromArgb(0x28, 0x22, 0xC5, 0x5E) : Color.FromArgb(0x20, 0x16, 0xA3, 0x4A));
        Resources["KoffiWarningBrush"] = FrozenBrush(dark ? Color.FromRgb(0xFB, 0xBF, 0x24) : Color.FromRgb(0xB4, 0x53, 0x09));
        Resources["KoffiWarningBgBrush"] = FrozenBrush(dark ? Color.FromArgb(0x24, 0xF5, 0x9E, 0x0B) : Color.FromArgb(0x1E, 0xD9, 0x77, 0x06));
        Resources["KoffiDangerBrush"] = FrozenBrush(dark ? Color.FromRgb(0xF8, 0x71, 0x71) : Color.FromRgb(0xB9, 0x1C, 0x1C));
        Resources["KoffiDangerBgBrush"] = FrozenBrush(dark ? Color.FromArgb(0x24, 0xEF, 0x44, 0x44) : Color.FromArgb(0x1E, 0xDC, 0x26, 0x26));
        Resources["KoffiAccentBrush"] = FrozenBrush(dark ? Color.FromRgb(0x60, 0xA5, 0xFA) : Color.FromRgb(0x00, 0x67, 0xC0));
        Resources["KoffiAccentBgBrush"] = FrozenBrush(dark ? Color.FromArgb(0x28, 0x3B, 0x82, 0xF6) : Color.FromArgb(0x1C, 0x00, 0x67, 0xC0));
        Resources["KoffiPrimaryButtonBg"] = FrozenBrush(dark ? Color.FromRgb(0x00, 0x78, 0xD4) : Color.FromRgb(0x00, 0x67, 0xC0));
        Resources["KoffiPrimaryButtonHoverBg"] = FrozenBrush(dark ? Color.FromRgb(0x19, 0x8C, 0xE6) : Color.FromRgb(0x00, 0x5A, 0xA6));
        Resources["KoffiPrimaryButtonPressedBg"] = FrozenBrush(dark ? Color.FromRgb(0x00, 0x62, 0xAE) : Color.FromRgb(0x00, 0x4C, 0x8C));
        Resources["KoffiPopupBg"] = FrozenBrush(dark ? Color.FromRgb(0x25, 0x26, 0x2B) : Color.FromRgb(0xFB, 0xFB, 0xFC));
        Resources["KoffiToastBg"] = FrozenBrush(dark ? Color.FromArgb(0xF2, 0x22, 0x24, 0x29) : Color.FromArgb(0xF5, 0xFF, 0xFF, 0xFF));
        Resources["KoffiLogoTileBg"] = FrozenBrush(dark ? Color.FromRgb(0x18, 0x19, 0x1D) : Color.FromRgb(0xFF, 0xFF, 0xFF));
    }

    private static bool ShouldShowSetupWizard()
    {
        var exeDir = AppContext.BaseDirectory.TrimEnd('\\', '/');
        var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var accepted = State.AcceptedInstallPath ?? "";
        var installed = WindowsInstallationService.GetExistingInstalledInfo();

        bool inAcceptedLocation =
            exeDir.StartsWith(programFiles, StringComparison.OrdinalIgnoreCase) ||
            exeDir.StartsWith(Path.Combine(localAppData, "Programs", "KOFFi"), StringComparison.OrdinalIgnoreCase) ||
            (installed is not null && string.Equals(exeDir, installed.InstallDir, StringComparison.OrdinalIgnoreCase)) ||
            (!string.IsNullOrEmpty(accepted) && string.Equals(exeDir, accepted.TrimEnd('\\', '/'), StringComparison.OrdinalIgnoreCase));

        // Dependencies only trigger wizard when missing OR when a newer KOFFi version bumped pinned dependency versions
        var depState = DependencyManifest.LoadState(PlatformServices.GetAppDataDirectory());
        bool needsPinnedDepsUpgrade = DependencyManifest.NeedsDependencyUpgrade(depState, AppState.AppVersion);

        return !inAcceptedLocation || State.HasMissingRequiredTools || needsPinnedDepsUpgrade;
    }

    private void ShowMainWindow(string? initialIpaPath = null)
    {
        if (_mainWindow is null)
        {
            _mainWindow = new MainWindow(State, PlatformServices);
            MainWindow = _mainWindow;
            _mainWindow.Closed += (_, _) => Shutdown();
            _mainWindow.Show();
        }

        if (!string.IsNullOrEmpty(initialIpaPath))
        {
            State.OpenIncomingIpa(initialIpaPath);
        }
    }

    private void ActivatePrimaryWindow()
    {
        var win = _mainWindow ?? Windows.OfType<Window>().FirstOrDefault();
        if (win is null) return;
        if (win.WindowState == WindowState.Minimized)
            win.WindowState = WindowState.Normal;
        win.Activate();
        win.Topmost = true;
        win.Topmost = false;
        win.Focus();
    }

    private void OnDispatcherUnhandledException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        try
        {
            State?.Log($"Необработанная ошибка UI: {e.Exception.Message}");
            if (State is not null) State.StatusText = $"Ошибка: {e.Exception.Message}";
        }
        catch { }
        e.Handled = true;
    }

    private void OnUnobservedTaskException(object? sender, UnobservedTaskExceptionEventArgs e)
    {
        try
        {
            State?.Log($"Фоновая ошибка: {e.Exception.GetBaseException().Message}");
        }
        catch { }
        e.SetObserved();
    }

    private void OnDomainUnhandledException(object sender, UnhandledExceptionEventArgs e)
    {
        try { State?.Vault.ClearActiveIpatoolSlotSync(); } catch { }
    }

    public void ReleaseSingleInstanceLock()
    {
        _ipc?.Dispose();
        _ipc = null;
    }

    protected override void OnExit(ExitEventArgs e)
    {
        ApplicationThemeManager.Changed -= OnApplicationThemeChanged;
        State?.Shutdown();
        _ipc?.Dispose();
        _ipc = null;
        base.OnExit(e);
    }
}
