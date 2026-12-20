using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using KOFFi.Core.Models;
using KOFFi.Core.State;
using Wpf.Ui.Controls;
using TextBlock = System.Windows.Controls.TextBlock;

namespace KOFFi.Windows.Views.Pages;

public partial class MyDevicePage : UserControl
{
    private readonly AppState _state;
    private readonly DispatcherTimer _filterDebounceTimer;
    private bool _onlyUpdates;

    public sealed record DeviceCardItem(
        DeviceInstalledApp App,
        bool HasLocal,
        DeviceAppUpdateInfo? Update,
        IReadOnlyList<ConnectedDevice> OtherDevices)
    {
        public bool HasUpdate => Update is not null;
        public string UpdateBadgeText => Update is not null ? $"v{Update.LatestVersion}" : "";
        public string UpdateTooltip => Update is not null ? $"В каталоге доступна более новая версия v{Update.LatestVersion}" : "";
        public bool HasAccountEmail => !string.IsNullOrEmpty(App.AppleAccountEmail);
        public bool HasOtherDevices => OtherDevices.Count > 0;
        public string OtherDeviceBtnLabel => OtherDevices.Count == 1 ? $"На {OtherDevices[0].Name}" : "На другой";
    }

    public sealed record DeviceCardPair(DeviceCardItem Left, DeviceCardItem? Right);

    public MyDevicePage(AppState state)
    {
        InitializeComponent();
        _state = state;

        _filterDebounceTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(120) };
        _filterDebounceTimer.Tick += (_, _) =>
        {
            _filterDebounceTimer.Stop();
            RefreshAppsGrid();
        };

        _state.DevicesChanged += RefreshUI;
        _state.LocalLibraryChanged += RefreshAppsGrid;
        _state.TransferQueue.CollectionChanged += (_, _) => RefreshTransferQueue();
        _state.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(AppState.DeviceStorage) or nameof(AppState.IsLoadingDeviceInfo) or nameof(AppState.SelectedDeviceUdid))
                RefreshUI();
        };

        Loaded += (_, _) =>
        {
            if (_state.SelectedDevice is not null && _state.DeviceApps.Count == 0 && !_state.IsLoadingDeviceInfo)
            {
                _ = _state.LoadDeviceDetailsAsync();
            }
            RefreshUI();
        };

        RefreshUI();
    }

    private void RefreshUI()
    {
        DeviceAppsCountText.Text = _state.DeviceApps.Count > 0 ? $" · {_state.DeviceApps.Count}" : "";
        RefreshTransferQueue();

        var dev = _state.SelectedDevice;
        if (dev is null)
        {
            DeviceHeaderPanel.Visibility = Visibility.Collapsed;
            LoadingAppsPanel.Visibility = Visibility.Collapsed;
            EmptyAppsText.Visibility = Visibility.Collapsed;
            DeviceAppsListBox.Visibility = Visibility.Collapsed;
            DeviceAppsListBox.ItemsSource = null;
            NoDeviceCard.Visibility = Visibility.Visible;
            return;
        }

        DeviceHeaderPanel.Visibility = Visibility.Visible;
        NoDeviceCard.Visibility = Visibility.Collapsed;

        DeviceNameText.Text = dev.Name;
        DeviceMetaText.Text = $"iOS {dev.IosVersion} • Подключение: {dev.ConnectionType}";

        if (_state.Devices.Count > 1)
        {
            MultiDeviceBadgeText.Text = $"Подключено устройств: {_state.Devices.Count}";
            MultiDeviceBadge.Visibility = Visibility.Visible;
        }
        else
        {
            MultiDeviceBadge.Visibility = Visibility.Collapsed;
        }

        var storage = _state.DeviceStorage;
        if (storage is not null)
        {
            StoragePanel.Visibility = Visibility.Visible;
            LoadingInfoPanel.Visibility = Visibility.Collapsed;
            StorageFreeText.Text = $"Свободно {storage.FormattedAvailable} из {storage.FormattedTotal}";
            StorageFreeText.Foreground = (Brush)FindResource(storage.IsLowSpace ? "KoffiWarningBrush" : "KoffiSuccessBrush");
            StorageBar.Value = storage.UsedFraction;
            StorageBar.Foreground = (Brush)FindResource(storage.IsLowSpace ? "KoffiWarningBrush" : "KoffiPrimaryButtonBg");
        }
        else if (_state.IsLoadingDeviceInfo)
        {
            StoragePanel.Visibility = Visibility.Collapsed;
            LoadingInfoPanel.Visibility = Visibility.Visible;
        }
        else
        {
            StoragePanel.Visibility = Visibility.Collapsed;
            LoadingInfoPanel.Visibility = Visibility.Collapsed;
        }

        RefreshAppsGrid();
    }

    private void RefreshTransferQueue()
    {
        TransferItemsPanel.Children.Clear();
        if (_state.TransferQueue.Count == 0)
        {
            TransferCard.Visibility = Visibility.Collapsed;
            return;
        }

        TransferCard.Visibility = Visibility.Visible;
        TransferCardTitle.Text = $"Готово к переносу на другой iPhone ({_state.TransferQueue.Count})";

        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");
        var subtleBg = (Brush)FindResource("SubtleFillColorSecondaryBrush");

        foreach (var item in _state.TransferQueue.ToList())
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var icon = new AppIconControl { IconSize = 38, Margin = new Thickness(0, 0, 12, 0) };
            icon.BindIdentifier($"dev_{item.BundleId}", "", item.BundleId, item.Name, null, _state.Icons);
            Grid.SetColumn(icon, 0);

            var info = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            info.Children.Add(new TextBlock { Text = item.Name, FontSize = 13.5, FontWeight = FontWeights.SemiBold });
            info.Children.Add(new TextBlock { Text = $"Выгружено с «{item.SourceDeviceName}»", FontSize = 11.5, Foreground = secondaryBrush });
            Grid.SetColumn(info, 1);

            var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            if (_state.Devices.Count == 0)
            {
                right.Children.Add(new TextBlock { Text = "Подключите второй iPhone", FontSize = 11.5, Foreground = secondaryBrush, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) });
            }
            else if (_state.Devices.Count == 1)
            {
                var target = _state.Devices[0];
                var instBtn = new Wpf.Ui.Controls.Button
                {
                    Content = $"Установить на {target.Name}",
                    Padding = new Thickness(10, 4, 10, 4),
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    Margin = new Thickness(0, 0, 6, 0)
                };
                instBtn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiSecondaryButton");
                instBtn.Click += (_, _) => _state.InstallIpa(item.IpaPath, item.Name, target.Udid);
                right.Children.Add(instBtn);
            }
            else
            {
                var menuBtn = new Wpf.Ui.Controls.Button
                {
                    Content = "Установить на…",
                    Padding = new Thickness(10, 4, 10, 4),
                    FontSize = 12,
                    Margin = new Thickness(0, 0, 6, 0)
                };
                menuBtn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiSecondaryButton");
                var menu = new ContextMenu();
                foreach (var d in _state.Devices)
                {
                    var mi = new System.Windows.Controls.MenuItem { Header = d.Name };
                    mi.Click += (_, _) => _state.InstallIpa(item.IpaPath, item.Name, d.Udid);
                    menu.Items.Add(mi);
                }
                menuBtn.Click += (_, _) => { menu.PlacementTarget = menuBtn; menu.IsOpen = true; };
                right.Children.Add(menuBtn);
            }

            var closeBtn = new Wpf.Ui.Controls.Button
            {
                Icon = new SymbolIcon(SymbolRegular.Dismiss16),
                Padding = new Thickness(6, 4, 6, 4)
            };
            closeBtn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiSecondaryButton");
            closeBtn.Click += (_, _) => _state.TransferQueue.Remove(item);
            right.Children.Add(closeBtn);
            Grid.SetColumn(right, 2);

            grid.Children.Add(icon);
            grid.Children.Add(info);
            grid.Children.Add(right);

            TransferItemsPanel.Children.Add(new Border
            {
                Background = subtleBg,
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(10),
                Margin = new Thickness(0, 0, 0, 8),
                Child = grid
            });
        }
    }

    private void RefreshAppsGrid()
    {
        if (_state.SelectedDevice is null) return;

        int updatesCount = _state.DeviceApps.Count(a => _state.AvailableUpdate(a) is not null);
        OnlyUpdatesBtn.Visibility = updatesCount > 0 ? Visibility.Visible : Visibility.Collapsed;
        OnlyUpdatesBtn.Content = $"Обновления ({updatesCount})";
        OnlyUpdatesBtn.SetResourceReference(FrameworkElement.StyleProperty, _onlyUpdates ? "KoffiPrimaryButton" : "KoffiSecondaryButton");

        var q = (AppFilterBox.Text ?? "").Trim();
        var filtered = _state.DeviceApps.Where(app =>
        {
            if (_onlyUpdates && _state.AvailableUpdate(app) is null) return false;
            if (string.IsNullOrEmpty(q)) return true;
            return app.Name.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                   app.BundleId.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                   app.AppleAccountEmail.Contains(q, StringComparison.OrdinalIgnoreCase);
        }).ToList();

        InstalledHeaderText.Text = $"Установленные приложения ({filtered.Count})";

        if (_state.IsLoadingDeviceInfo && _state.DeviceApps.Count == 0)
        {
            LoadingAppsPanel.Visibility = Visibility.Visible;
            EmptyAppsText.Visibility = Visibility.Collapsed;
            DeviceAppsListBox.Visibility = Visibility.Collapsed;
            DeviceAppsListBox.ItemsSource = null;
            return;
        }
        LoadingAppsPanel.Visibility = Visibility.Collapsed;

        if (filtered.Count == 0)
        {
            EmptyAppsText.Text = _onlyUpdates
                ? "Нет приложений с доступными обновлениями в каталоге."
                : "Список пуст или разблокируйте iPhone и нажмите «Доверять».";
            EmptyAppsText.Visibility = Visibility.Visible;
            DeviceAppsListBox.Visibility = Visibility.Collapsed;
            DeviceAppsListBox.ItemsSource = null;
            return;
        }

        EmptyAppsText.Visibility = Visibility.Collapsed;
        DeviceAppsListBox.Visibility = Visibility.Visible;

        var otherDevices = _state.Devices.Where(d => d.Udid != _state.SelectedDeviceUdid).ToList();
        var pairs = new List<DeviceCardPair>((filtered.Count + 1) / 2);

        for (int i = 0; i < filtered.Count; i += 2)
        {
            var leftApp = filtered[i];
            var leftCard = new DeviceCardItem(
                leftApp,
                _state.ExistingLocalIpa(leftApp.BundleId) is not null,
                _state.AvailableUpdate(leftApp),
                otherDevices);

            DeviceCardItem? rightCard = null;
            if (i + 1 < filtered.Count)
            {
                var rightApp = filtered[i + 1];
                rightCard = new DeviceCardItem(
                    rightApp,
                    _state.ExistingLocalIpa(rightApp.BundleId) is not null,
                    _state.AvailableUpdate(rightApp),
                    otherDevices);
            }

            pairs.Add(new DeviceCardPair(leftCard, rightCard));
        }

        DeviceAppsListBox.ItemsSource = pairs;
    }

    private void DeviceCard_Loaded(object sender, RoutedEventArgs e)
        => BindDeviceCardIcon(sender as Border, (sender as FrameworkElement)?.DataContext);

    private void DeviceCard_DataContextChanged(object sender, DependencyPropertyChangedEventArgs e)
        => BindDeviceCardIcon(sender as Border, e.NewValue);

    private void BindDeviceCardIcon(Border? border, object? dataContext)
    {
        if (border is not { Child: Grid g } || dataContext is not DeviceCardPair pair) return;
        var item = Grid.GetColumn(border) == 0 ? pair.Left : pair.Right;
        if (item is null) return;

        foreach (var child in g.Children)
        {
            if (child is AppIconControl icon)
            {
                icon.BindIdentifier($"dev_{item.App.BundleId}", item.App.AppId, item.App.BundleId, item.App.Name, null, _state.Icons);
                break;
            }
        }
    }

    private void ExportDeviceApp_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: DeviceCardItem card })
        {
            _state.ExportDeviceAppAndTransfer(card.App, null, useExactInstalledVersion: false);
        }
    }

    private void TransferToOtherDevice_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { Tag: DeviceCardItem card } btn) return;
        if (card.OtherDevices.Count == 1)
        {
            _state.ExportDeviceAppAndTransfer(card.App, card.OtherDevices[0].Udid, useExactInstalledVersion: false);
        }
        else if (card.OtherDevices.Count > 1)
        {
            var menu = new ContextMenu();
            foreach (var target in card.OtherDevices)
            {
                var mi = new System.Windows.Controls.MenuItem { Header = target.Name };
                mi.Click += (_, _) => _state.ExportDeviceAppAndTransfer(card.App, target.Udid, useExactInstalledVersion: false);
                menu.Items.Add(mi);
            }
            menu.PlacementTarget = btn;
            menu.IsOpen = true;
        }
    }

    private void DeviceCard_RightClick(object sender, MouseButtonEventArgs e)
    {
        if (sender is not Border { Tag: DeviceCardItem card } border) return;
        var app = card.App;

        var ctx = new ContextMenu();
        var mLatest = new System.Windows.Controls.MenuItem { Header = "Выгрузить последнюю версию" };
        mLatest.Click += (_, _) => _state.ExportDeviceAppAndTransfer(app, null, useExactInstalledVersion: false);
        ctx.Items.Add(mLatest);

        if (!string.IsNullOrEmpty(app.ExternalVersionId))
        {
            var verLbl = string.IsNullOrEmpty(app.Version) ? app.ExternalVersionId : $"v{app.Version}";
            var mExact = new System.Windows.Controls.MenuItem { Header = $"Выгрузить точную установленную версию ({verLbl})" };
            mExact.Click += (_, _) => _state.ExportDeviceAppAndTransfer(app, null, useExactInstalledVersion: true);
            ctx.Items.Add(mExact);
        }

        var mCopy = new System.Windows.Controls.MenuItem { Header = "Скопировать Bundle ID" };
        mCopy.Click += (_, _) =>
        {
            Clipboard.SetText(app.BundleId);
            _state.StatusText = $"Скопировано: {app.BundleId}";
        };
        ctx.Items.Add(mCopy);
        ctx.Items.Add(new Separator());

        var mDel = new System.Windows.Controls.MenuItem { Header = "Удалить с iPhone…" };
        mDel.Click += (_, _) => ConfirmAndUninstall(app);
        ctx.Items.Add(mDel);

        border.ContextMenu = ctx;
        ctx.IsOpen = true;
    }

    private void ConfirmAndUninstall(DeviceInstalledApp app)
    {
        var devName = _state.SelectedDevice?.Name ?? "iPhone";
        var res = System.Windows.MessageBox.Show(
            $"Приложение «{app.Name}» ({app.BundleId}) и его данные будут удалены с «{devName}».",
            "Удалить приложение с iPhone?",
            System.Windows.MessageBoxButton.OKCancel,
            System.Windows.MessageBoxImage.Warning);
        if (res == System.Windows.MessageBoxResult.OK)
        {
            _state.UninstallDeviceApp(app);
        }
    }

    private void OnlyUpdatesBtn_Click(object sender, RoutedEventArgs e)
    {
        _onlyUpdates = !_onlyUpdates;
        RefreshAppsGrid();
    }

    private void AppFilterBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        _filterDebounceTimer.Stop();
        _filterDebounceTimer.Start();
    }

    private async void RefreshBtn_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            await _state.RefreshDevicesAsync();
            await _state.LoadDeviceDetailsAsync();
        }
        catch (Exception ex)
        {
            _state.Log($"Ошибка обновления устройства: {ex.Message}");
        }
    }
}
