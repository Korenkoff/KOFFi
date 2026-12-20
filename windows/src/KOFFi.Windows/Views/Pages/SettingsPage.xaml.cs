using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using KOFFi.Core.Services;
using KOFFi.Core.State;
using KOFFi.Windows.Services;

namespace KOFFi.Windows.Views.Pages;

public partial class SettingsPage : UserControl
{
    private readonly AppState _state;
    private readonly DispatcherTimer _logsRefreshTimer;
    private bool _syncing;
    private bool _showLogs;

    public SettingsPage(AppState state)
    {
        InitializeComponent();
        _state = state;

        _logsRefreshTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(120) };
        _logsRefreshTimer.Tick += (_, _) =>
        {
            _logsRefreshTimer.Stop();
            RefreshLogsNow();
        };

        _state.PropertyChanged += OnStatePropertyChanged;
        _state.CatalogChanged += RefreshCatalogInfo;
        _state.Logs.CollectionChanged += (_, _) => ScheduleRefreshLogs();

        Loaded += (_, _) =>
        {
            if (_state.HasMissingRequiredTools) ProToolsExpander.IsExpanded = true;
            RefreshAll();
        };

        RefreshAll();
    }

    private void OnStatePropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(AppState.IsSyncingCatalog):
            case nameof(AppState.LastCatalogSync):
                RefreshCatalogInfo();
                break;
            case nameof(AppState.DownloadsDir):
            case nameof(AppState.CustomDownloadsPath):
            case nameof(AppState.InstallAfterDownload):
                RefreshGeneral();
                break;
            case nameof(AppState.IpatoolPath):
            case nameof(AppState.ZsignPath):
            case nameof(AppState.Pymobiledevice3Path):
            case nameof(AppState.SideloadCliPath):
            case nameof(AppState.AnisetteServerUrl):
                RefreshToolFields();
                break;
            case nameof(AppState.OpenProToolsSignal):
                ProToolsExpander.IsExpanded = true;
                break;
            case nameof(AppState.OpenLogsSignal):
                ProToolsExpander.IsExpanded = true;
                _showLogs = true;
                RefreshLogs();
                break;
        }
    }

    private void RefreshAll()
    {
        RefreshCatalogInfo();
        RefreshGeneral();
        RefreshAboutInfo();
        RefreshToolFields();
        RefreshLogs();
    }

    private void RefreshAboutInfo()
    {
        var depState = DependencyManifest.LoadState(_state.Platform.GetAppDataDirectory());
        var pymdPin = depState?.Pymobiledevice3Version ?? DependencyManifest.PinnedPymobiledevice3Version;
        AppVersionInfoText.Text = $"KOFFi v{AppState.AppVersion} • {WindowsPlatformServices.GetWindowsDisplayName()}";
        AppInstallInfoText.Text = $"Папка: {AppContext.BaseDirectory.TrimEnd('\\', '/')} • pymobiledevice3 v{pymdPin}";
    }

    private void RefreshCatalogInfo()
    {
        CatalogInfoText.Text = $"Открытые источники • {_state.Catalog.Count} прил.";
        LastSyncText.Text = _state.LastCatalogSync.HasValue
            ? $"Последнее обновление: {_state.LastCatalogSync.Value.ToLocalTime():g}"
            : "Последнее обновление: Ещё не обновлялась";
        SyncNowBtn.IsEnabled = !_state.IsSyncingCatalog;
    }

    private void RefreshGeneral()
    {
        _syncing = true;
        InstallAfterDownloadToggle.IsChecked = _state.InstallAfterDownload;
        DownloadsPathText.Text = _state.DownloadsDir;
        ResetDownloadsDirBtn.Visibility = _state.CustomDownloadsPath is not null ? Visibility.Visible : Visibility.Collapsed;
        _syncing = false;
    }

    private void RefreshToolFields()
    {
        _syncing = true;
        if (IpatoolBox.Text != _state.IpatoolPath) IpatoolBox.Text = _state.IpatoolPath;
        if (ZsignBox.Text != _state.ZsignPath) ZsignBox.Text = _state.ZsignPath;
        if (PymdBox.Text != _state.Pymobiledevice3Path) PymdBox.Text = _state.Pymobiledevice3Path;
        if (SideloadBox.Text != _state.SideloadCliPath) SideloadBox.Text = _state.SideloadCliPath;
        if (AnisetteBox.Text != _state.AnisetteServerUrl) AnisetteBox.Text = _state.AnisetteServerUrl;

        var ok = (Brush)FindResource("KoffiSuccessBrush");
        var err = (Brush)FindResource("KoffiDangerBrush");
        var opt = (Brush)FindResource("TextFillColorTertiaryBrush");

        IpatoolDot.Fill = string.IsNullOrEmpty(_state.IpatoolPath) ? err : ok;
        ZsignDot.Fill = string.IsNullOrEmpty(_state.ZsignPath) ? opt : ok;
        PymdDot.Fill = string.IsNullOrEmpty(_state.Pymobiledevice3Path) ? err : ok;
        SideloadDot.Fill = string.IsNullOrEmpty(_state.SideloadCliPath) ? opt : ok;
        _syncing = false;
    }

    private void ScheduleRefreshLogs()
    {
        if (!_logsRefreshTimer.IsEnabled)
        {
            _logsRefreshTimer.Start();
        }
    }

    private void RefreshLogs() => RefreshLogsNow();

    private void RefreshLogsNow()
    {
        ToggleLogsBtn.Content = _showLogs ? "Скрыть журнал" : $"Журнал ({_state.Logs.Count})";
        LogsContainer.Visibility = _showLogs ? Visibility.Visible : Visibility.Collapsed;
        if (_showLogs)
        {
            LogsTextBox.Text = string.Join(Environment.NewLine, _state.Logs);
            LogsTextBox.ScrollToEnd();
        }
    }

    private void SafetyGuide_Click(object sender, RoutedEventArgs e) => _state.RequestSafetyGuide();
    private void SyncNowBtn_Click(object sender, RoutedEventArgs e) => _ = _state.SyncAllCatalogsAsync();

    private void ExportDump_Click(object sender, RoutedEventArgs e)
    {
        var path = FileDialogHelper.SaveJsonFile($"KOFFi-dump-{DateTime.Now:yyyy-MM-dd}.json");
        if (!string.IsNullOrEmpty(path)) _state.ExportSafeDump(path);
    }

    private void ImportDump_Click(object sender, RoutedEventArgs e)
    {
        var path = FileDialogHelper.PickFile("Выберите дамп KOFFi (.json)", "JSON дамп (*.json)|*.json");
        if (!string.IsNullOrEmpty(path))
        {
            _state.ImportSafeDump(path, replaceExisting: ReplaceOnImportToggle.IsChecked == true);
        }
    }

    private void InstallAfterDownloadToggle_Changed(object sender, RoutedEventArgs e)
    {
        if (_syncing) return;
        _state.InstallAfterDownload = InstallAfterDownloadToggle.IsChecked == true;
    }

    private void ChangeDownloadsDir_Click(object sender, RoutedEventArgs e)
    {
        var dir = FileDialogHelper.PickFolder("Выберите папку для скачанных .ipa", _state.DownloadsDir);
        if (!string.IsNullOrEmpty(dir)) _state.SetDownloadsDirectory(dir);
    }

    private void ResetDownloadsDir_Click(object sender, RoutedEventArgs e) => _state.ResetDownloadsDirectory();
    private void OpenDownloadsDir_Click(object sender, RoutedEventArgs e) => _state.Platform.OpenFolder(_state.DownloadsDir);

    private void ClearIconCache_Click(object sender, RoutedEventArgs e)
    {
        _state.Icons.ClearCache();
        IconImageLoader.Clear();
        _state.StatusText = "Кэш иконок очищен";
    }

    private void ToolPath_Changed(object sender, TextChangedEventArgs e)
    {
        if (_syncing) return;
        if (ReferenceEquals(sender, IpatoolBox)) _state.IpatoolPath = IpatoolBox.Text.Trim();
        else if (ReferenceEquals(sender, ZsignBox)) _state.ZsignPath = ZsignBox.Text.Trim();
        else if (ReferenceEquals(sender, PymdBox)) _state.Pymobiledevice3Path = PymdBox.Text.Trim();
        else if (ReferenceEquals(sender, SideloadBox)) _state.SideloadCliPath = SideloadBox.Text.Trim();
        else if (ReferenceEquals(sender, AnisetteBox))
        {
            var clean = AppState.SanitizeAnisetteUrl(AnisetteBox.Text);
            if (clean is not null) _state.AnisetteServerUrl = clean;
        }
    }

    private void BrowseIpatool_Click(object sender, RoutedEventArgs e)
    {
        var p = FileDialogHelper.PickFile("Укажите ipatool.exe", "Исполняемые файлы (*.exe)|*.exe|Все файлы (*.*)|*.*");
        if (!string.IsNullOrEmpty(p)) _state.IpatoolPath = p;
    }

    private void BrowseZsign_Click(object sender, RoutedEventArgs e)
    {
        var p = FileDialogHelper.PickFile("Укажите zsign.exe", "Исполняемые файлы (*.exe)|*.exe|Все файлы (*.*)|*.*");
        if (!string.IsNullOrEmpty(p)) _state.ZsignPath = p;
    }

    private void BrowsePymd_Click(object sender, RoutedEventArgs e)
    {
        var p = FileDialogHelper.PickFile("Укажите pymobiledevice3.exe", "Исполняемые файлы (*.exe)|*.exe|Все файлы (*.*)|*.*");
        if (!string.IsNullOrEmpty(p)) _state.Pymobiledevice3Path = p;
    }

    private void BrowseSideload_Click(object sender, RoutedEventArgs e)
    {
        var p = FileDialogHelper.PickFile("Укажите emload.exe или splice.exe", "Исполняемые файлы (*.exe)|*.exe|Все файлы (*.*)|*.*");
        if (!string.IsNullOrEmpty(p)) _state.SideloadCliPath = p;
    }

    private void DetectTools_Click(object sender, RoutedEventArgs e) => _state.DetectTools(forceReset: true);

    private void ReinstallDeps_Click(object sender, RoutedEventArgs e)
    {
        var wizard = new SetupWizardWindow(_state, () =>
        {
            RefreshToolFields();
            RefreshAboutInfo();
        }, forceReinstallDeps: true);
        DialogHelper.ShowModal(Window.GetWindow(this), wizard);
        RefreshToolFields();
        RefreshAboutInfo();
    }

    private async void UpdateFromInstaller_Click(object sender, RoutedEventArgs e)
    {
        var installerPath = FileDialogHelper.PickFile(
            "Выберите локальный инсталлятор KOFFi",
            "Инсталлятор KOFFi (*.exe)|*.exe");
        if (string.IsNullOrEmpty(installerPath)) return;

        var res = System.Windows.MessageBox.Show(
            $"Запустить обновление из файла «{System.IO.Path.GetFileName(installerPath)}»?\n\nТекущее окно KOFFi закроется, а ваши аккаунты, зашифрованный сейф и настройки сохранятся.",
            "Обновление KOFFi",
            System.Windows.MessageBoxButton.OKCancel,
            System.Windows.MessageBoxImage.Question);

        if (res != System.Windows.MessageBoxResult.OK) return;

        try
        {
            if (Application.Current is App app)
            {
                await WindowsInstallationService.LaunchLocalInstallerAndShutdownAsync(app, _state, installerPath);
            }
        }
        catch (Exception ex)
        {
            _state.Log($"Не удалось запустить инсталлятор: {ex.Message}");
            _state.StatusText = $"Ошибка запуска инсталлятора: {ex.Message}";
        }
    }

    private void OpenHelpersDir_Click(object sender, RoutedEventArgs e)
    {
        var dir = System.IO.Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "KOFFi",
            "Helpers");
        _state.Platform.OpenFolder(dir);
    }

    private void ToggleLogs_Click(object sender, RoutedEventArgs e)
    {
        _showLogs = !_showLogs;
        RefreshLogs();
    }

    private void CopyLogs_Click(object sender, RoutedEventArgs e)
    {
        if (_state.Logs.Count == 0) return;
        Clipboard.SetText(string.Join(Environment.NewLine, _state.Logs));
        _state.StatusText = "Журнал событий скопирован";
    }

    private void ClearLogs_Click(object sender, RoutedEventArgs e)
    {
        _state.ClearLogs();
        RefreshLogs();
    }

    private void ResetCatalog_Click(object sender, RoutedEventArgs e) => _state.ResetCatalogToDefaults();
}
