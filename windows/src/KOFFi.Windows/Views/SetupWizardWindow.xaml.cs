using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using KOFFi.Core.Services;
using KOFFi.Core.State;
using KOFFi.Windows.Services;
using Wpf.Ui.Controls;
using TextBlock = System.Windows.Controls.TextBlock;

namespace KOFFi.Windows.Views;

public partial class SetupWizardWindow : FluentWindow
{
    private readonly AppState _state;
    private readonly Action _onFinish;
    private readonly bool _forceReinstallDeps;
    private readonly InstalledAppRecord? _existingInstall;
    private readonly DependencyState? _depState;
    private readonly bool _needsDepsUpgrade;
    private string _installDir;
    private bool _isInstalling;
    private string _lastFullError = "";

    private readonly string _defaultProgramsDir;
    private readonly string _desktopDir;

    public SetupWizardWindow(AppState state, Action onFinish, bool forceReinstallDeps = false)
    {
        InitializeComponent();
        _state = state;
        _onFinish = onFinish;
        _forceReinstallDeps = forceReinstallDeps;

        _defaultProgramsDir = WindowsInstallationService.DefaultInstallDir;
        _desktopDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
            "KOFFi");

        _existingInstall = WindowsInstallationService.GetExistingInstalledInfo();
        _depState = DependencyManifest.LoadState(_state.Platform.GetAppDataDirectory());
        _needsDepsUpgrade = DependencyManifest.NeedsDependencyUpgrade(_depState, AppState.AppVersion);

        // If KOFFi is already installed in a specific folder, preselect it so installing a newer version upgrades in place
        _installDir = _existingInstall?.InstallDir ?? _defaultProgramsDir;

        RefreshStatusUI();
    }

    private bool IsInTargetDir =>
        string.Equals(
            AppContext.BaseDirectory.TrimEnd('\\', '/'),
            _installDir.TrimEnd('\\', '/'),
            StringComparison.OrdinalIgnoreCase);

    private bool IsUpgradeMode =>
        !IsInTargetDir &&
        _existingInstall is not null &&
        string.Equals(_existingInstall.InstallDir.TrimEnd('\\', '/'), _installDir.TrimEnd('\\', '/'), StringComparison.OrdinalIgnoreCase);

    private bool ShouldInstallOrUpdatePymd =>
        _forceReinstallDeps ||
        _needsDepsUpgrade ||
        string.IsNullOrEmpty(_state.Pymobiledevice3Path) ||
        !File.Exists(_state.Pymobiledevice3Path);

    private bool ShouldInstallIpatool =>
        string.IsNullOrEmpty(_state.IpatoolPath) ||
        !File.Exists(_state.IpatoolPath);

    private string InstallDisplayName
    {
        get
        {
            var norm = _installDir.TrimEnd('\\', '/');
            if (string.Equals(norm, _defaultProgramsDir, StringComparison.OrdinalIgnoreCase))
                return "Программы";
            if (string.Equals(norm, _desktopDir, StringComparison.OrdinalIgnoreCase))
                return "Рабочий стол";
            return Path.GetFileName(norm);
        }
    }

    private void RefreshStatusUI()
    {
        var successBrush = (Brush)FindResource("KoffiSuccessBrush");
        var warningBrush = (Brush)FindResource("KoffiWarningBrush");
        var accentBrush = (Brush)FindResource("KoffiAccentBrush");

        if (_forceReinstallDeps)
        {
            WizardTitleText.Text = $"Обновление движков KOFFi v{AppState.AppVersion}";
            WizardSubtitleText.Text = "Переустанавливаем закреплённые версии движков для текущей версии KOFFi";
        }
        else if (IsUpgradeMode && !string.IsNullOrEmpty(_existingInstall?.Version))
        {
            WizardTitleText.Text = $"Обновление KOFFi ({_existingInstall.Version} → {AppState.AppVersion})";
            WizardSubtitleText.Text = "Ваши аккаунты, сейф токенов и настройки полностью сохранятся";
        }
        else
        {
            WizardTitleText.Text = $"Установка KOFFi v{AppState.AppVersion}";
            WizardSubtitleText.Text = "Проверяем совместимость и подготавливаем всё для работы с iPhone";
        }

        // 1. OS check (accurate Windows 11 vs Windows 10 detection)
        OsStatusSubtitle.Text = $"{WindowsPlatformServices.GetWindowsDisplayName()} поддерживается";

        // 2. Apple USB driver check
        bool driverOk = WindowsAppleDriverCheck.IsAppleUsbDriverInstalled();
        DriverStatusIcon.Symbol = driverOk ? SymbolRegular.CheckmarkCircle24 : SymbolRegular.Warning24;
        DriverStatusIcon.Foreground = driverOk ? successBrush : warningBrush;
        DriverStatusSubtitle.Text = driverOk
            ? "Обнаружен драйвер Apple Mobile Device Support"
            : "Для подключения iPhone по USB установите «Устройства Apple» из Microsoft Store";
        OpenAppleDevicesBtn.Visibility = driverOk ? Visibility.Collapsed : Visibility.Visible;

        // 3. Install dir
        DirStatusIcon.Symbol = IsInTargetDir ? SymbolRegular.CheckmarkCircle24 : SymbolRegular.Folder24;
        DirStatusIcon.Foreground = IsInTargetDir ? successBrush : accentBrush;
        DirTitleText.Text = $"Папка «{InstallDisplayName}»";
        DirSubtitleText.Text = IsInTargetDir
            ? $"Установлено в {_installDir}"
            : (IsUpgradeMode ? $"Обновим KOFFi в {_installDir}" : $"Установим KOFFi в {_installDir} (с удалением через Панель управления)");
        DirSubtitleText.ToolTip = _installDir;
        DesktopShortcutCheck.Visibility = !IsInTargetDir && !_forceReinstallDeps ? Visibility.Visible : Visibility.Collapsed;

        // 4. ipatool (bundled locally in Helpers\, or downloaded once if missing)
        bool ipatoolOk = !ShouldInstallIpatool;
        IpatoolIcon.Symbol = ipatoolOk ? SymbolRegular.CheckmarkCircle24 : SymbolRegular.ArrowDownload24;
        IpatoolIcon.Foreground = ipatoolOk ? successBrush : accentBrush;
        IpatoolSubtitle.Text = ipatoolOk
            ? "Готов к работе (локальный ipatool.exe)"
            : "Установится локально в Helpers (ipatool-rs)";

        // 5. pymobiledevice3 (pinned version tied to KOFFi release!)
        bool pymdReady = !ShouldInstallOrUpdatePymd;
        PymdIcon.Symbol = pymdReady ? SymbolRegular.CheckmarkCircle24 : SymbolRegular.ArrowDownload24;
        PymdIcon.Foreground = pymdReady ? successBrush : accentBrush;
        PymdSubtitle.Text = pymdReady
            ? $"Готов к работе (закреплена версия v{_depState?.Pymobiledevice3Version ?? DependencyManifest.PinnedPymobiledevice3Version})"
            : (_needsDepsUpgrade
                ? $"Обновим под KOFFi v{AppState.AppVersion} → pymobiledevice3 v{DependencyManifest.PinnedPymobiledevice3Version}"
                : $"Установится pymobiledevice3 v{DependencyManifest.PinnedPymobiledevice3Version} (Python 3.12, фикс. версия)");

        if (_isInstalling)
        {
            PrimaryActionBtn.Content = IsUpgradeMode ? "Обновляем..." : "Устанавливаем...";
        }
        else if (_forceReinstallDeps)
        {
            PrimaryActionBtn.Content = "Обновить движки";
        }
        else if (IsInTargetDir && ipatoolOk && pymdReady)
        {
            PrimaryActionBtn.Content = "Начать работу";
        }
        else if (IsUpgradeMode)
        {
            PrimaryActionBtn.Content = $"Обновить KOFFi до v{AppState.AppVersion}";
        }
        else if (!IsInTargetDir && ipatoolOk && pymdReady)
        {
            PrimaryActionBtn.Content = $"Установить в «{InstallDisplayName}»";
        }
        else
        {
            PrimaryActionBtn.Content = "Установить всё автоматически";
        }
    }

    private void ChangeDirBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_isInstalling) return;
        PopulateLocationPresets();
        LocationPopup.IsOpen = !LocationPopup.IsOpen;
    }

    private void PopulateLocationPresets()
    {
        LocationPresetItemsPanel.Children.Clear();
        var successBrush = (Brush)FindResource("KoffiSuccessBrush");
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");

        (string Title, string Path, SymbolRegular Icon)[] presets =
        [
            ("Программы (рекомендуется)", _defaultProgramsDir, SymbolRegular.Folder24),
            ("Рабочий стол", _desktopDir, SymbolRegular.Apps24),
        ];

        foreach (var preset in presets)
        {
            bool selected = string.Equals(_installDir.TrimEnd('\\', '/'), preset.Path.TrimEnd('\\', '/'), StringComparison.OrdinalIgnoreCase);
            LocationPresetItemsPanel.Children.Add(MakeLocationButton(preset.Title, preset.Path, preset.Icon, selected, successBrush, secondaryBrush, () =>
            {
                _installDir = preset.Path;
                LocationPopup.IsOpen = false;
                RefreshStatusUI();
            }));
        }

        LocationPresetItemsPanel.Children.Add(new Separator { Margin = new Thickness(0, 4, 0, 4), Opacity = 0.25 });
        LocationPresetItemsPanel.Children.Add(MakeLocationButton("Выбрать другую папку…", "Указать вручную в Проводнике", SymbolRegular.FolderOpen20, false, successBrush, secondaryBrush, () =>
        {
            LocationPopup.IsOpen = false;
            var picked = FileDialogHelper.PickFolder("Выберите папку для установки KOFFi", _installDir);
            if (!string.IsNullOrEmpty(picked) && AppState.SanitizeLocalPath(picked) is { } safePicked)
            {
                _installDir = WindowsInstallationService.NormalizeCustomInstallDirectory(safePicked);
                RefreshStatusUI();
            }
        }));
    }

    private static Wpf.Ui.Controls.Button MakeLocationButton(
        string title, string subtitle, SymbolRegular icon, bool selected, Brush successBrush, Brush secondaryBrush, Action onClick)
    {
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var left = new SymbolIcon
        {
            Symbol = icon,
            FontSize = 16,
            Foreground = selected ? successBrush : secondaryBrush,
            Margin = new Thickness(0, 0, 10, 0),
            VerticalAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(left, 0);

        var text = new StackPanel();
        text.Children.Add(new TextBlock { Text = title, FontSize = 12.5, FontWeight = FontWeights.Medium, TextTrimming = TextTrimming.CharacterEllipsis });
        text.Children.Add(new TextBlock { Text = subtitle, FontSize = 10.5, Foreground = secondaryBrush, TextTrimming = TextTrimming.CharacterEllipsis });
        Grid.SetColumn(text, 1);

        grid.Children.Add(left);
        grid.Children.Add(text);

        if (selected)
        {
            var chk = new SymbolIcon { Symbol = SymbolRegular.CheckmarkCircle20, Foreground = successBrush, FontSize = 15, Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(chk, 2);
            grid.Children.Add(chk);
        }

        var btn = new Wpf.Ui.Controls.Button
        {
            Content = grid,
            Appearance = ControlAppearance.Transparent,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(8, 6, 8, 6)
        };
        btn.Click += (_, _) => onClick();
        return btn;
    }

    private void OpenAppleDevicesStore_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            Process.Start(new ProcessStartInfo
            {
                FileName = "ms-windows-store://pdp/?productid=9NP83LWLPZ9K",
                UseShellExecute = true
            });
        }
        catch { }
    }

    private void SkipBtn_Click(object sender, RoutedEventArgs e)
    {
        if (!_forceReinstallDeps)
        {
            _state.AcceptedInstallPath = AppContext.BaseDirectory.TrimEnd('\\', '/');
        }
        FinishAndOpenMain();
    }

    private void CopyErrorLog_Click(object sender, RoutedEventArgs e)
    {
        if (!string.IsNullOrEmpty(_lastFullError))
        {
            Clipboard.SetText(_lastFullError);
            StepText.Text = "Подробности ошибки скопированы";
        }
    }

    private async void PrimaryActionBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_isInstalling) return;

        ErrorBox.Visibility = Visibility.Collapsed;
        ErrorText.Text = "";
        _lastFullError = "";

        if (!_forceReinstallDeps && IsInTargetDir && !ShouldInstallIpatool && !ShouldInstallOrUpdatePymd)
        {
            _state.AcceptedInstallPath = AppContext.BaseDirectory.TrimEnd('\\', '/');
            FinishAndOpenMain();
            return;
        }

        _isInstalling = true;
        SkipBtn.Visibility = Visibility.Collapsed;
        ChangeDirBtn.IsEnabled = false;
        DesktopShortcutCheck.IsEnabled = false;
        PrimaryActionBtn.IsEnabled = false;
        ProgressPanel.Visibility = Visibility.Visible;
        InstallProgressBar.Value = 0.05;
        RefreshStatusUI();

        try
        {
            if (ShouldInstallIpatool || _forceReinstallDeps)
            {
                // Prefer local bundled Helpers\ipatool.exe if present; only download if truly missing
                _state.DetectTools(forceReset: true);
                if (string.IsNullOrEmpty(_state.IpatoolPath) || !File.Exists(_state.IpatoolPath))
                {
                    await InstallIpatoolSilentlyAsync();
                    _state.DetectTools(forceReset: true);
                }
                RefreshStatusUI();
            }

            if (ShouldInstallOrUpdatePymd)
            {
                await InstallPymobiledevice3SilentlyAsync();
                _state.DetectTools(forceReset: true);
                RefreshStatusUI();
            }
            else if (_depState is null && !string.IsNullOrEmpty(_state.Pymobiledevice3Path))
            {
                // Record current pinned state so future launches stay locked to this KOFFi version
                var pySpec = RuntimeInformation.OSArchitecture == Architecture.Arm64
                    ? DependencyManifest.PinnedArm64PythonSpec
                    : DependencyManifest.PinnedPythonVersion;
                DependencyManifest.SaveState(_state.Platform.GetAppDataDirectory(), AppState.AppVersion, pySpec);
            }

            if (!_forceReinstallDeps && !IsInTargetDir)
            {
                StepText.Text = IsUpgradeMode
                    ? $"Обновляем KOFFi в папке «{InstallDisplayName}»..."
                    : $"Устанавливаем KOFFi в папку «{InstallDisplayName}»...";
                InstallProgressBar.Value = 0.90;

                bool makeDesktopIcon = DesktopShortcutCheck.IsChecked == true;
                var targetExe = await Task.Run(() =>
                    WindowsInstallationService.CopySelfToTargetDirectory(_installDir, AppState.AppVersion));
                WindowsInstallationService.RegisterSelfInstall(_installDir, targetExe, AppState.AppVersion, makeDesktopIcon);

                _state.AcceptedInstallPath = _installDir.TrimEnd('\\', '/');
                await _state.FlushPendingWritesAsync();

                InstallProgressBar.Value = 1.0;
                StepText.Text = $"Запускаем KOFFi из папки «{InstallDisplayName}»...";
                await Task.Delay(250);

                if (Application.Current is App app)
                {
                    app.ReleaseSingleInstanceLock();
                }

                Process.Start(new ProcessStartInfo
                {
                    FileName = targetExe,
                    WorkingDirectory = _installDir,
                    UseShellExecute = true
                });
                Application.Current.Shutdown();
                return;
            }

            // Ensure Control Panel & .ipa registration is up to date when already in target folder
            if (!_forceReinstallDeps && IsInTargetDir)
            {
                var curExe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "KOFFi.exe");
                WindowsInstallationService.RegisterSelfInstall(_installDir, curExe, AppState.AppVersion, createDesktopShortcut: false);
                _state.AcceptedInstallPath = AppContext.BaseDirectory.TrimEnd('\\', '/');
                await _state.FlushPendingWritesAsync();
            }

            InstallProgressBar.Value = 1.0;
            StepText.Text = "Готово!";
            await Task.Delay(250);
            FinishAndOpenMain();
        }
        catch (Exception ex)
        {
            _lastFullError = ex.Message;
            _state.Log($"Ошибка мастера установки: {ex.Message}");
            ErrorText.Text = ExtractConciseError(ex.Message);
            ErrorBox.Visibility = Visibility.Visible;
            ProgressPanel.Visibility = Visibility.Collapsed;
        }
        finally
        {
            _isInstalling = false;
            SkipBtn.Visibility = Visibility.Visible;
            ChangeDirBtn.IsEnabled = true;
            DesktopShortcutCheck.IsEnabled = true;
            PrimaryActionBtn.IsEnabled = true;
            RefreshStatusUI();
        }
    }

    private async Task InstallIpatoolSilentlyAsync()
    {
        var helpersDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "KOFFi",
            "Helpers");
        Directory.CreateDirectory(helpersDir);
        var destPath = Path.Combine(helpersDir, "ipatool.exe");

        StepText.Text = "Скачиваем модуль App Store (ipatool-rs)...";
        InstallProgressBar.Value = 0.14;

        const string zipUrl = "https://github.com/Kosthi/ipatool-rs/releases/latest/download/ipatool-rs-x86_64-pc-windows-msvc.zip";
        using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(2) };
        var zipBytes = await HttpDownloadLimiter.FetchHttpsBytesAsync(
            http,
            zipUrl,
            maxBytes: 100 * 1024 * 1024,
            userAgent: $"KOFFi-Windows/{AppState.AppVersion}")
            ?? throw new InvalidOperationException("Не удалось скачать архив ipatool-rs с GitHub Releases");

        StepText.Text = "Проверяем и распаковываем ipatool.exe...";
        InstallProgressBar.Value = 0.26;

        await Task.Run(() => AtomicFileOperations.ExtractValidatedPeFromZipBytes(
            zipBytes,
            name => name.StartsWith("ipatool", StringComparison.OrdinalIgnoreCase) &&
                    name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase),
            destPath));

        _state.IpatoolPath = destPath;
    }

    private async Task InstallPymobiledevice3SilentlyAsync()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var localBin = Path.Combine(home, ".local", "bin");
        Directory.CreateDirectory(localBin);
        var uvPath = Path.Combine(localBin, "uv.exe");

        if (!File.Exists(uvPath))
        {
            var isArm64 = RuntimeInformation.OSArchitecture == Architecture.Arm64;
            var triple = isArm64 ? "aarch64-pc-windows-msvc" : "x86_64-pc-windows-msvc";
            var archiveUrl = $"https://github.com/astral-sh/uv/releases/latest/download/uv-{triple}.zip";
            var shaUrl = archiveUrl + ".sha256";

            StepText.Text = "Скачиваем портативный менеджер пакетов (uv)...";
            InstallProgressBar.Value = 0.36;

            using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(2) };
            var shaBytesTask = HttpDownloadLimiter.FetchHttpsBytesAsync(http, shaUrl, maxBytes: 64 * 1024, userAgent: $"KOFFi-Windows/{AppState.AppVersion}");
            var zipBytes = await HttpDownloadLimiter.FetchHttpsBytesAsync(http, archiveUrl, maxBytes: 100 * 1024 * 1024, userAgent: $"KOFFi-Windows/{AppState.AppVersion}")
                           ?? throw new InvalidOperationException("Не удалось скачать архив uv с GitHub Releases");

            StepText.Text = "Проверяем контрольную сумму SHA-256...";
            InstallProgressBar.Value = 0.48;

            var shaBytes = await shaBytesTask ?? throw new InvalidOperationException("Не удалось получить контрольную сумму SHA-256 для uv");
            var shaContent = System.Text.Encoding.UTF8.GetString(shaBytes);
            var expectedHash = shaContent.Split([' ', '\t', '\r', '\n'], StringSplitOptions.RemoveEmptyEntries)
                .FirstOrDefault()?.ToLowerInvariant() ?? "";
            if (expectedHash.Length != 64 || !expectedHash.All(Uri.IsHexDigit))
                throw new InvalidOperationException("Некорректный формат SHA-256 для uv");

            var actualHash = Convert.ToHexString(SHA256.HashData(zipBytes)).ToLowerInvariant();
            if (!string.Equals(actualHash, expectedHash, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Контрольная сумма SHA-256 не совпала — загрузка прервана");

            StepText.Text = "Проверяем и распаковываем uv.exe...";
            InstallProgressBar.Value = 0.56;

            await Task.Run(() => AtomicFileOperations.ExtractValidatedPeFromZipBytes(
                zipBytes,
                name => string.Equals(name, "uv.exe", StringComparison.OrdinalIgnoreCase),
                uvPath));
        }

        // Install pinned pymobiledevice3 version on Python 3.12 (never floats unexpectedly on PyPI)
        var isWindowsArm64 = RuntimeInformation.OSArchitecture == Architecture.Arm64;
        var pythonSpec = isWindowsArm64
            ? DependencyManifest.PinnedArm64PythonSpec
            : DependencyManifest.PinnedPythonVersion;
        var pinnedPkg = DependencyManifest.GetPinnedPymobiledevice3PackageSpec();

        StepText.Text = $"Устанавливаем {pinnedPkg} (Python {DependencyManifest.PinnedPythonVersion})...";
        InstallProgressBar.Value = 0.72;

        var res = await ShellEngine.Shared.RunAsync(
            uvPath,
            ["tool", "install", "--force", "--managed-python", "--python", pythonSpec, pinnedPkg],
            timeout: TimeSpan.FromMinutes(5),
            onLine: line => _state.Log(line));

        // Fallback 1: if explicit platform spec is rejected by an older uv build on ARM64
        if (res.ExitCode != 0 && isWindowsArm64)
        {
            StepText.Text = $"Повторная установка {pinnedPkg}...";
            res = await ShellEngine.Shared.RunAsync(
                uvPath,
                ["tool", "install", "--force", "--managed-python", "--python", DependencyManifest.PinnedPythonVersion, pinnedPkg],
                timeout: TimeSpan.FromMinutes(5),
                onLine: line => _state.Log(line));
        }

        // Fallback 2: if the exact pinned patch version was yanked from PyPI, install latest stable on Python 3.12
        if (res.ExitCode != 0)
        {
            var errLow = (res.Stderr + "\n" + res.Stdout).ToLowerInvariant();
            if (errLow.Contains("no solution found") || errLow.Contains("yanked") || errLow.Contains("was not found"))
            {
                StepText.Text = "Устанавливаем стабильную версию pymobiledevice3 (Python 3.12)...";
                res = await ShellEngine.Shared.RunAsync(
                    uvPath,
                    ["tool", "install", "--force", "--managed-python", "--python", pythonSpec, "pymobiledevice3"],
                    timeout: TimeSpan.FromMinutes(5),
                    onLine: line => _state.Log(line));
            }
        }

        if (res.ExitCode != 0)
        {
            var raw = string.IsNullOrWhiteSpace(res.Stderr) ? res.Stdout : res.Stderr;
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(raw) ? $"Код выхода {res.ExitCode}" : raw.Trim());
        }

        DependencyManifest.SaveState(_state.Platform.GetAppDataDirectory(), AppState.AppVersion, pythonSpec);
        InstallProgressBar.Value = 0.86;
    }

    private static string ExtractConciseError(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "Неизвестная ошибка установки.";
        var lines = raw.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

        var important = lines.Where(l =>
            l.StartsWith("error:", StringComparison.OrdinalIgnoreCase) ||
            l.StartsWith("×", StringComparison.Ordinal) ||
            l.Contains("failed", StringComparison.OrdinalIgnoreCase) ||
            l.Contains("No solution found", StringComparison.OrdinalIgnoreCase) ||
            l.Contains("Could not", StringComparison.OrdinalIgnoreCase)).TakeLast(3).ToList();

        if (important.Count > 0)
        {
            return "Ошибка установки: " + string.Join(" ", important);
        }

        var nonNoise = lines.Where(l =>
            !l.StartsWith("Downloading ", StringComparison.OrdinalIgnoreCase) &&
            !l.StartsWith("Downloaded ", StringComparison.OrdinalIgnoreCase) &&
            !l.StartsWith("Resolved ", StringComparison.OrdinalIgnoreCase) &&
            !l.StartsWith("Prepared ", StringComparison.OrdinalIgnoreCase) &&
            !l.StartsWith("Installed ", StringComparison.OrdinalIgnoreCase)).TakeLast(3).ToList();

        var summary = nonNoise.Count > 0 ? string.Join(" ", nonNoise) : lines.Last();
        return $"Ошибка установки: {summary}";
    }

    private void FinishAndOpenMain()
    {
        _onFinish();
        Close();
    }
}
