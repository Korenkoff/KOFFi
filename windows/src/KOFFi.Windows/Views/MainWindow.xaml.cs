using System.Collections.Specialized;
using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using KOFFi.Core.Models;
using KOFFi.Core.State;
using KOFFi.Windows.Services;
using KOFFi.Windows.Views.Dialogs;
using KOFFi.Windows.Views.Pages;
using Wpf.Ui.Appearance;
using Wpf.Ui.Controls;
using TextBlock = System.Windows.Controls.TextBlock;

namespace KOFFi.Windows.Views;

public partial class MainWindow : FluentWindow
{
    private readonly AppState _state;
    private readonly WindowsPlatformServices _platform;

    private readonly StorePage _storePage;
    private readonly LocalLibraryPage _libraryPage;
    private readonly InstallFilePage _installPage;
    private readonly MyDevicePage _devicePage;
    private readonly AccountsPage _accountsPage;
    private readonly SettingsPage _settingsPage;

    public MainWindow(AppState state, WindowsPlatformServices platform)
    {
        InitializeComponent();

        _state = state;
        _platform = platform;

        _storePage = new StorePage(state);
        _libraryPage = new LocalLibraryPage(state);
        _installPage = new InstallFilePage(state);
        _devicePage = new MyDevicePage(state);
        _accountsPage = new AccountsPage(state);
        _settingsPage = new SettingsPage(state);

        SourceInitialized += (_, _) => _platform.UsbMonitor.AttachToWindow(this);
        Activated += (_, _) =>
        {
            if (!_state.IsBusy) _ = _state.RefreshDevicesAsync(silent: true);
        };

        _state.PropertyChanged += OnStatePropertyChanged;
        _state.DevicesChanged += UpdateSidebarFooter;
        _state.AccountsChanged += UpdateSidebarFooter;
        _state.LocalLibraryChanged += UpdateSidebarBadges;
        _state.SignedRecordsChanged += UpdateSidebarBadges;
        _state.TransferQueue.CollectionChanged += OnTransferQueueChanged;
        _state.QueuedOperations.CollectionChanged += OnQueuedOperationsChanged;
        _state.LoginRequested += OpenLoginDialog;
        _state.ManualAddRequested += OpenManualAddDialog;
        _state.SafetyGuideRequested += OpenSafetyGuideDialog;

        Closed += OnWindowClosed;

        NavigateTo(_state.SelectedTab);
        UpdateSidebarFooter();
        UpdateSidebarBadges();
        UpdateStatusToast();
    }

    private void OnWindowClosed(object? sender, EventArgs e)
    {
        _state.PropertyChanged -= OnStatePropertyChanged;
        _state.DevicesChanged -= UpdateSidebarFooter;
        _state.AccountsChanged -= UpdateSidebarFooter;
        _state.LocalLibraryChanged -= UpdateSidebarBadges;
        _state.SignedRecordsChanged -= UpdateSidebarBadges;
        _state.TransferQueue.CollectionChanged -= OnTransferQueueChanged;
        _state.QueuedOperations.CollectionChanged -= OnQueuedOperationsChanged;
        _state.LoginRequested -= OpenLoginDialog;
        _state.ManualAddRequested -= OpenManualAddDialog;
        _state.SafetyGuideRequested -= OpenSafetyGuideDialog;
    }

    private void OnTransferQueueChanged(object? sender, NotifyCollectionChangedEventArgs e) => UpdateSidebarBadges();
    private void OnQueuedOperationsChanged(object? sender, NotifyCollectionChangedEventArgs e) => UpdateStatusToast();

    private void OnStatePropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(AppState.SelectedTab):
                NavigateTo(_state.SelectedTab);
                break;
            case nameof(AppState.StoreSearchQuery):
                if (GlobalSearchBox.Text != _state.StoreSearchQuery)
                    GlobalSearchBox.Text = _state.StoreSearchQuery;
                break;
            case nameof(AppState.IsBusy):
            case nameof(AppState.StatusText):
            case nameof(AppState.ProgressValue):
            case nameof(AppState.ProgressDetail):
            case nameof(AppState.CurrentOperationTitle):
            case nameof(AppState.BatchCompletedCount):
            case nameof(AppState.BatchTotalCount):
            case nameof(AppState.CanCancelCurrentOperation):
                UpdateStatusToast();
                AccountSwitcherBtn.IsEnabled = !_state.IsBusy;
                break;
            case nameof(AppState.DeviceStorage):
            case nameof(AppState.SelectedDeviceUdid):
            case nameof(AppState.ActiveAccountId):
                UpdateSidebarFooter();
                break;
        }
    }

    private void NavigateTo(SidebarTab tab)
    {
        PageHost.Content = tab switch
        {
            SidebarTab.Store => _storePage,
            SidebarTab.Library => _libraryPage,
            SidebarTab.InstallFile => _installPage,
            SidebarTab.MyDevice => _devicePage,
            SidebarTab.Accounts => _accountsPage,
            SidebarTab.Settings => _settingsPage,
            _ => _storePage
        };

        NavStore.IsChecked = tab == SidebarTab.Store;
        NavLibrary.IsChecked = tab == SidebarTab.Library;
        NavInstall.IsChecked = tab == SidebarTab.InstallFile;
        NavDevice.IsChecked = tab == SidebarTab.MyDevice;
        NavAccounts.IsChecked = tab == SidebarTab.Accounts;
        NavSettings.IsChecked = tab == SidebarTab.Settings;
    }

    private void NavTab_Click(object sender, RoutedEventArgs e)
    {
        if (sender is RadioButton { Tag: string tag } && Enum.TryParse<SidebarTab>(tag, out var tab))
        {
            _state.SelectedTab = tab;
        }
    }

    private void UpdateSidebarBadges()
    {
        LibraryBadgeText.Text = _state.LocalIpas.Count.ToString();
        LibraryBadgeText.Visibility = _state.LocalIpas.Count > 0 ? Visibility.Visible : Visibility.Collapsed;

        int expiring = _state.ExpiringSignedCount;
        ExpiringBadgeText.Text = expiring.ToString();
        ExpiringBadgeBorder.Visibility = expiring > 0 ? Visibility.Visible : Visibility.Collapsed;
        ExpiringBadgeBorder.ToolTip = $"Подписей с истекающим сроком (≤ 2 дн.): {expiring}";

        TransferBadgeText.Text = _state.TransferQueue.Count.ToString();
        TransferBadgeText.Visibility = _state.TransferQueue.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateSidebarFooter()
    {
        var dev = _state.SelectedDevice;
        var successBrush = (Brush)FindResource("KoffiSuccessBrush");
        var warningBrush = (Brush)FindResource("KoffiWarningBrush");
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");
        var tertiaryBrush = (Brush)FindResource("TextFillColorTertiaryBrush");

        if (dev is not null)
        {
            SidebarDeviceIcon.Foreground = successBrush;
            DeviceStatusDot.Fill = successBrush;
            SidebarDeviceName.Text = dev.Name;
            SidebarDeviceSub.Text = _state.DeviceStorage is not null
                ? $"Свободно {_state.DeviceStorage.FormattedAvailable}"
                : "Готов к установке";
        }
        else
        {
            SidebarDeviceIcon.Foreground = secondaryBrush;
            DeviceStatusDot.Fill = tertiaryBrush;
            SidebarDeviceName.Text = "Нет iPhone";
            SidebarDeviceSub.Text = "Подключите кабель";
        }

        var acc = _state.ActiveAccount;
        if (acc is not null)
        {
            SidebarAccountIcon.Symbol = acc.HasStoredToken ? SymbolRegular.CheckmarkCircle20 : SymbolRegular.Warning20;
            SidebarAccountIcon.Foreground = acc.HasStoredToken ? successBrush : warningBrush;
            SidebarAccountName.Text = acc.Label;
            SidebarAccountRegion.Text = acc.Region;
        }
        else
        {
            SidebarAccountIcon.Symbol = SymbolRegular.PersonAdd20;
            SidebarAccountIcon.Foreground = secondaryBrush;
            SidebarAccountName.Text = "Выбрать аккаунт";
            SidebarAccountRegion.Text = "";
        }
    }

    private void CloseAllPopovers()
    {
        DevicePopoverPanel.Visibility = Visibility.Collapsed;
        AccountPopoverPanel.Visibility = Visibility.Collapsed;
        QueuePopoverPanel.Visibility = Visibility.Collapsed;
        PopoverDismissLayer.Visibility = Visibility.Collapsed;
    }

    private void TogglePopover(Border panel)
    {
        bool willOpen = panel.Visibility != Visibility.Visible;
        CloseAllPopovers();
        if (willOpen)
        {
            PopoverDismissLayer.Visibility = Visibility.Visible;
            panel.Visibility = Visibility.Visible;
        }
    }

    private void PopoverDismissLayer_MouseDown(object sender, MouseButtonEventArgs e)
    {
        CloseAllPopovers();
    }

    private void PopoverPanel_MouseDown(object sender, MouseButtonEventArgs e)
    {
        e.Handled = true;
    }

    private void UpdateStatusToast()
    {
        bool show = _state.ShowStatusToast;
        StatusToastBorder.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        if (!show)
        {
            if (QueuePopoverPanel.Visibility == Visibility.Visible) CloseAllPopovers();
            return;
        }

        ToastSpinner.Visibility = _state.IsBusy ? Visibility.Visible : Visibility.Collapsed;
        ToastInfoIcon.Visibility = _state.IsBusy ? Visibility.Collapsed : Visibility.Visible;
        ToastStatusText.Text = _state.StatusText;
        ToastStatusText.ToolTip = _state.StatusText;
        ToastDetailText.Text = _state.ProgressDetail;
        ToastDetailText.Visibility = string.IsNullOrEmpty(_state.ProgressDetail) ? Visibility.Collapsed : Visibility.Visible;

        if (_state.ProgressValue.HasValue)
        {
            ToastPercentText.Text = $"{(int)(_state.ProgressValue.Value * 100)}%";
            ToastPercentText.Visibility = Visibility.Visible;
            ToastProgressBar.Value = _state.ProgressValue.Value;
            ToastProgressBar.Visibility = Visibility.Visible;
        }
        else
        {
            ToastPercentText.Visibility = Visibility.Collapsed;
            ToastProgressBar.Visibility = Visibility.Collapsed;
        }

        ToastCancelOpBtn.Visibility = _state.IsBusy && _state.CanCancelCurrentOperation ? Visibility.Visible : Visibility.Collapsed;
        ToastDismissBtn.Visibility = !_state.IsBusy ? Visibility.Visible : Visibility.Collapsed;

        bool hasQueue = _state.IsBusy && (_state.BatchTotalCount > 1 || _state.QueuedOperations.Count > 0);
        if (hasQueue)
        {
            int cur = Math.Min(_state.BatchCompletedCount + 1, Math.Max(1, _state.BatchTotalCount));
            QueueCountBtn.Content = $"{cur} из {Math.Max(1, _state.BatchTotalCount)}";
            QueueCountBtn.Visibility = Visibility.Visible;
            if (QueuePopoverPanel.Visibility == Visibility.Visible) PopulateQueuePopup();
        }
        else
        {
            QueueCountBtn.Visibility = Visibility.Collapsed;
            if (QueuePopoverPanel.Visibility == Visibility.Visible) CloseAllPopovers();
        }
    }

    // MARK: - Popups

    private void DeviceSwitcherBtn_Click(object sender, RoutedEventArgs e)
    {
        DevicePopupItemsPanel.Children.Clear();
        var successBrush = (Brush)FindResource("KoffiSuccessBrush");
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");

        if (_state.Devices.Count == 0)
        {
            DevicePopupItemsPanel.Children.Add(new TextBlock
            {
                Text = "Подключите iPhone по кабелю",
                FontSize = 12,
                Foreground = secondaryBrush,
                Margin = new Thickness(8, 4, 8, 4)
            });
        }
        else
        {
            foreach (var dev in _state.Devices)
            {
                bool selected = dev.Udid == _state.SelectedDeviceUdid;
                var row = new StackPanel { Orientation = Orientation.Horizontal };
                row.Children.Add(new SymbolIcon
                {
                    Symbol = selected ? SymbolRegular.CheckmarkCircle20 : SymbolRegular.Phone20,
                    Foreground = selected ? successBrush : secondaryBrush,
                    Margin = new Thickness(0, 0, 8, 0),
                    VerticalAlignment = VerticalAlignment.Center
                });
                var textStack = new StackPanel();
                textStack.Children.Add(new TextBlock { Text = dev.Name, FontSize = 12.5, FontWeight = FontWeights.Medium });
                textStack.Children.Add(new TextBlock { Text = dev.Subtitle, FontSize = 11, Foreground = secondaryBrush });
                row.Children.Add(textStack);

                var btn = new Wpf.Ui.Controls.Button
                {
                    Content = row,
                    Appearance = ControlAppearance.Transparent,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Left,
                    Padding = new Thickness(8, 6, 8, 6)
                };
                btn.Click += (_, _) =>
                {
                    CloseAllPopovers();
                    _state.SelectDevice(dev.Udid);
                };
                DevicePopupItemsPanel.Children.Add(btn);
            }
        }
        TogglePopover(DevicePopoverPanel);
    }

    private void AccountSwitcherBtn_Click(object sender, RoutedEventArgs e)
    {
        AccountPopupItemsPanel.Children.Clear();
        var successBrush = (Brush)FindResource("KoffiSuccessBrush");
        var warningBrush = (Brush)FindResource("KoffiWarningBrush");
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");

        if (_state.Accounts.Count == 0)
        {
            AccountPopupItemsPanel.Children.Add(new TextBlock
            {
                Text = "Нет добавленных аккаунтов",
                FontSize = 12,
                Foreground = secondaryBrush,
                Margin = new Thickness(8, 4, 8, 4)
            });
        }
        else
        {
            foreach (var acc in _state.Accounts)
            {
                bool active = acc.Id == _state.ActiveAccountId;
                var grid = new Grid();
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var icon = new SymbolIcon
                {
                    Symbol = active ? SymbolRegular.CheckmarkCircle20 : (acc.HasStoredToken ? SymbolRegular.Person20 : SymbolRegular.LockClosed20),
                    Foreground = active ? successBrush : (acc.HasStoredToken ? secondaryBrush : warningBrush),
                    Margin = new Thickness(0, 0, 8, 0),
                    VerticalAlignment = VerticalAlignment.Center
                };
                Grid.SetColumn(icon, 0);

                var textStack = new StackPanel();
                textStack.Children.Add(new TextBlock { Text = acc.Label, FontSize = 12.5, FontWeight = FontWeights.Medium, TextTrimming = TextTrimming.CharacterEllipsis });
                textStack.Children.Add(new TextBlock
                {
                    Text = acc.HasStoredToken ? acc.Email : "Нужен повторный вход",
                    FontSize = 11,
                    Foreground = acc.HasStoredToken ? secondaryBrush : warningBrush,
                    TextTrimming = TextTrimming.CharacterEllipsis
                });
                Grid.SetColumn(textStack, 1);

                var regionText = new TextBlock
                {
                    Text = acc.Region,
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(8, 0, 0, 0),
                    Foreground = secondaryBrush
                };
                Grid.SetColumn(regionText, 2);

                grid.Children.Add(icon);
                grid.Children.Add(textStack);
                grid.Children.Add(regionText);

                var btn = new Wpf.Ui.Controls.Button
                {
                    Content = grid,
                    Appearance = ControlAppearance.Transparent,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(8, 6, 8, 6)
                };
                btn.Click += (_, _) =>
                {
                    CloseAllPopovers();
                    if (acc.HasStoredToken) _state.SwitchAccount(acc);
                    else OpenLoginDialog(acc);
                };
                AccountPopupItemsPanel.Children.Add(btn);
            }
        }
        TogglePopover(AccountPopoverPanel);
    }

    private void QueueCountBtn_Click(object sender, RoutedEventArgs e)
    {
        PopulateQueuePopup();
        TogglePopover(QueuePopoverPanel);
    }

    private void PopulateQueuePopup()
    {
        QueuePopupItemsPanel.Children.Clear();
        ClearQueueBtn.Visibility = _state.QueuedOperations.Count > 0 ? Visibility.Visible : Visibility.Collapsed;

        if (!string.IsNullOrEmpty(_state.CurrentOperationTitle))
        {
            var curGrid = new Grid();
            curGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            curGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var stack = new StackPanel();
            stack.Children.Add(new TextBlock { Text = _state.CurrentOperationTitle, FontSize = 12.5, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
            stack.Children.Add(new TextBlock { Text = "Выполняется сейчас", FontSize = 11, Foreground = (Brush)FindResource("TextFillColorSecondaryBrush") });
            Grid.SetColumn(stack, 0);

            var stopBtn = new Wpf.Ui.Controls.Button
            {
                Content = "Стоп",
                Padding = new Thickness(8, 2, 8, 2),
                FontSize = 11
            };
            stopBtn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiSecondaryButton");
            stopBtn.Click += (_, _) => _state.CancelCurrentOperation();
            Grid.SetColumn(stopBtn, 1);

            curGrid.Children.Add(stack);
            curGrid.Children.Add(stopBtn);

            QueuePopupItemsPanel.Children.Add(new Border
            {
                Child = curGrid,
                Padding = new Thickness(8),
                CornerRadius = new CornerRadius(8),
                Background = (Brush)FindResource("KoffiAccentBgBrush"),
                Margin = new Thickness(0, 0, 0, 6)
            });
        }

        foreach (var item in _state.QueuedOperations)
        {
            var g = new Grid { Margin = new Thickness(4, 3, 4, 3) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var stack = new StackPanel();
            stack.Children.Add(new TextBlock { Text = item.Title, FontSize = 12, FontWeight = FontWeights.Medium, TextTrimming = TextTrimming.CharacterEllipsis });
            if (!string.IsNullOrEmpty(item.Subtitle))
                stack.Children.Add(new TextBlock { Text = item.Subtitle, FontSize = 11, Foreground = (Brush)FindResource("TextFillColorSecondaryBrush"), TextTrimming = TextTrimming.CharacterEllipsis });
            Grid.SetColumn(stack, 0);

            var remBtn = new Wpf.Ui.Controls.Button
            {
                Icon = new SymbolIcon(SymbolRegular.Dismiss16),
                Appearance = ControlAppearance.Transparent,
                Padding = new Thickness(4, 2, 4, 2),
                ToolTip = "Убрать из очереди"
            };
            remBtn.Click += (_, _) => { _state.CancelQueuedOperation(item.Id); PopulateQueuePopup(); };
            Grid.SetColumn(remBtn, 1);

            g.Children.Add(stack);
            g.Children.Add(remBtn);
            QueuePopupItemsPanel.Children.Add(g);
        }
    }

    // MARK: - Search & Actions

    private void GlobalSearchBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        var text = GlobalSearchBox.Text ?? "";
        _state.StoreSearchQuery = text;
        var trimmed = text.Trim();
        if (!string.IsNullOrEmpty(trimmed) && _state.SelectedTab != SidebarTab.Store)
        {
            _state.SelectedTab = SidebarTab.Store;
        }
        if (string.IsNullOrEmpty(trimmed))
        {
            _state.SearchResults.Clear();
        }
    }

    private void GlobalSearchBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter)
        {
            var q = (GlobalSearchBox.Text ?? "").Trim();
            if (!string.IsNullOrEmpty(q))
            {
                _state.SelectedTab = SidebarTab.Store;
                _ = _state.SearchAppStoreAsync(q);
            }
        }
    }

    private void AddAccountFromPopup_Click(object sender, RoutedEventArgs e)
    {
        CloseAllPopovers();
        OpenLoginDialog(null);
    }

    private async void RefreshDevicesMenu_Click(object sender, RoutedEventArgs e)
    {
        CloseAllPopovers();
        try
        {
            await _state.RefreshDevicesAsync();
            await _state.LoadDeviceDetailsAsync();
        }
        catch (Exception ex)
        {
            _state.Log($"Ошибка обновления устройств: {ex.Message}");
        }
    }

    private void ToastCancelOpBtn_Click(object sender, RoutedEventArgs e) => _state.CancelCurrentOperation();
    private void ToastDismissBtn_Click(object sender, RoutedEventArgs e) => _state.StatusText = "Готов к работе";
    private void ClearQueueBtn_Click(object sender, RoutedEventArgs e)
    {
        _state.ClearQueuedOperations();
        CloseAllPopovers();
    }

    // MARK: - Dialogs

    private void OpenLoginDialog(AppleAccountProfile? prefill)
    {
        var dlg = new AppleLoginDialog(_state, prefill);
        DialogHelper.ShowModal(this, dlg);
    }

    private void OpenManualAddDialog()
    {
        var dlg = new ManualAddAppDialog(_state);
        DialogHelper.ShowModal(this, dlg);
    }

    private void OpenSafetyGuideDialog()
    {
        var dlg = new SafetyGuideDialog();
        DialogHelper.ShowModal(this, dlg);
    }

    // MARK: - Global Drag & Drop (.ipa)

    private void Window_PreviewDragOver(object sender, DragEventArgs e)
    {
        // Let InstallFilePage handle drag-over & drop directly so its dashed DropZone highlights properly
        if (_state.SelectedTab == SidebarTab.InstallFile) return;

        if (HasIpaFile(e.Data))
        {
            e.Effects = DragDropEffects.Copy;
            GlobalDropOverlay.Visibility = Visibility.Visible;
            e.Handled = true;
        }
    }

    private void Window_PreviewDragLeave(object sender, DragEventArgs e)
    {
        GlobalDropOverlay.Visibility = Visibility.Collapsed;
    }

    private void Window_PreviewDrop(object sender, DragEventArgs e)
    {
        GlobalDropOverlay.Visibility = Visibility.Collapsed;
        if (_state.SelectedTab == SidebarTab.InstallFile) return;

        var ipa = ExtractFirstIpa(e.Data);
        if (!string.IsNullOrEmpty(ipa))
        {
            _state.OpenIncomingIpa(ipa);
            e.Handled = true;
        }
    }

    private static bool HasIpaFile(IDataObject data) => ExtractFirstIpa(data) is not null;

    private static string? ExtractFirstIpa(IDataObject data)
    {
        if (!data.GetDataPresent(DataFormats.FileDrop)) return null;
        if (data.GetData(DataFormats.FileDrop) is string[] files)
        {
            return files.FirstOrDefault(f =>
                string.Equals(Path.GetExtension(f), ".ipa", StringComparison.OrdinalIgnoreCase) && File.Exists(f));
        }
        return null;
    }

    // MARK: - Keyboard Shortcuts

    private void Window_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape && PopoverDismissLayer.Visibility == Visibility.Visible)
        {
            CloseAllPopovers();
            e.Handled = true;
            return;
        }

        if ((Keyboard.Modifiers & ModifierKeys.Control) == 0) return;
        bool shift = (Keyboard.Modifiers & ModifierKeys.Shift) != 0;

        switch (e.Key)
        {
            case Key.K when !shift: GlobalSearchBox.Focus(); GlobalSearchBox.SelectAll(); e.Handled = true; break;
            case Key.D1 when !shift: _state.SelectedTab = SidebarTab.Store; e.Handled = true; break;
            case Key.D2 when !shift: _state.SelectedTab = SidebarTab.Library; e.Handled = true; break;
            case Key.D3 when !shift: _state.SelectedTab = SidebarTab.InstallFile; e.Handled = true; break;
            case Key.D4 when !shift: _state.SelectedTab = SidebarTab.MyDevice; e.Handled = true; break;
            case Key.D5 when !shift: _state.SelectedTab = SidebarTab.Accounts; e.Handled = true; break;
            case Key.D6 when !shift: _state.SelectedTab = SidebarTab.Settings; e.Handled = true; break;
            case Key.OemComma when !shift: _state.SelectedTab = SidebarTab.Settings; e.Handled = true; break;
            case Key.O when !shift:
                var path = FileDialogHelper.PickFile("Выберите файл .ipa", "iOS App Package (*.ipa)|*.ipa");
                if (!string.IsNullOrEmpty(path)) _state.OpenIncomingIpa(path);
                e.Handled = true;
                break;
            case Key.R when !shift: _ = _state.SyncAllCatalogsAsync(); e.Handled = true; break;
            case Key.R when shift: _ = _state.ScanLocalLibraryAsync(); e.Handled = true; break;
            case Key.A when shift: OpenLoginDialog(null); e.Handled = true; break;
            case Key.D when shift: _state.Platform.OpenFolder(_state.DownloadsDir); e.Handled = true; break;
            case Key.L when shift: _state.OpenLogsInSettings(); e.Handled = true; break;
            case Key.U when !shift: _ = _state.RefreshDevicesAsync(); e.Handled = true; break;
            case Key.S when shift:
                var savePath = FileDialogHelper.SaveJsonFile($"KOFFi-dump-{DateTime.Now:yyyy-MM-dd}.json");
                if (!string.IsNullOrEmpty(savePath)) _state.ExportSafeDump(savePath);
                e.Handled = true;
                break;
            case Key.I when shift:
                var importPath = FileDialogHelper.PickFile("Загрузить дамп KOFFi", "JSON дамп (*.json)|*.json");
                if (!string.IsNullOrEmpty(importPath)) _state.ImportSafeDump(importPath, replaceExisting: false);
                e.Handled = true;
                break;
        }
    }
}
