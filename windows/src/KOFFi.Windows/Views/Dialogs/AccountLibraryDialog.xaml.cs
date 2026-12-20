using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using KOFFi.Core.Models;
using KOFFi.Core.State;
using KOFFi.Windows.Services;
using Wpf.Ui.Controls;

namespace KOFFi.Windows.Views.Dialogs;

public partial class AccountLibraryDialog : FluentWindow
{
    private sealed record LibraryRowViewModel(AccountLibraryItem Item, string ActionLabel);

    private readonly AppState _state;
    private readonly AppleAccountProfile _account;
    private readonly DispatcherTimer _searchDebounceTimer;

    public AccountLibraryDialog(AppState state, AppleAccountProfile account)
    {
        InitializeComponent();

        _state = state;
        _account = account;

        _searchDebounceTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(120) };
        _searchDebounceTimer.Tick += (_, _) =>
        {
            _searchDebounceTimer.Stop();
            RefreshList();
        };

        _state.OwnershipChanged += RefreshList;
        _state.DevicesChanged += RefreshList;
        Closed += (_, _) =>
        {
            _searchDebounceTimer.Stop();
            _state.OwnershipChanged -= RefreshList;
            _state.DevicesChanged -= RefreshList;
        };

        TitleText.Text = $"Библиотека «{account.Label}»";
        RefreshList();
    }

    private void RefreshList()
    {
        var all = _state.LibraryItems(_account);
        SubtitleText.Text = $"{_account.Email} [{_account.Region}] • Приложений: {all.Count}";

        var q = (SearchBox.Text ?? "").Trim();
        var filtered = string.IsNullOrEmpty(q)
            ? all
            : all.Where(i =>
                i.Name.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                i.EditionTitle.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                i.AppId.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                i.BundleId.Contains(q, StringComparison.OrdinalIgnoreCase)).ToList();

        if (filtered.Count == 0)
        {
            LibraryListBox.ItemsSource = null;
            LibraryListBox.Visibility = Visibility.Collapsed;
            EmptyTitleText.Text = all.Count == 0 ? "Библиотека пока пуста" : "Ничего не найдено";
            EmptySubtitleText.Text = all.Count == 0
                ? "Нажмите «Загрузить покупки из Apple ID» — откроется официальная страница Apple прямо внутри KOFFi, и все ваши приложения автоматически попадут сюда."
                : "Попробуйте другой запрос по названию, App ID или Bundle ID.";
            EmptyStateCard.Visibility = Visibility.Visible;
            return;
        }

        var actionLabel = _state.Devices.Count == 0 ? "Скачать" : "Установить";
        var rows = new List<LibraryRowViewModel>(filtered.Count);
        foreach (var item in filtered)
        {
            rows.Add(new LibraryRowViewModel(item, actionLabel));
        }

        EmptyStateCard.Visibility = Visibility.Collapsed;
        LibraryListBox.Visibility = Visibility.Visible;
        LibraryListBox.ItemsSource = rows;
    }

    private void LibraryRow_Loaded(object sender, RoutedEventArgs e)
        => BindRowIcon(sender as Border, (sender as FrameworkElement)?.DataContext);

    private void LibraryRow_DataContextChanged(object sender, DependencyPropertyChangedEventArgs e)
        => BindRowIcon(sender as Border, e.NewValue);

    private void BindRowIcon(Border? border, object? dataContext)
    {
        if (border is not { Child: Grid g } || dataContext is not LibraryRowViewModel vm) return;
        var item = vm.Item;
        foreach (var child in g.Children)
        {
            if (child is AppIconControl icon)
            {
                icon.BindIdentifier(item.CatalogAppId ?? $"lib_{item.Id}", item.AppId, item.BundleId, item.Name, item.IconUrl, _state.Icons);
                break;
            }
        }
    }

    private void VersionBtn_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { Tag: AccountLibraryItem item }) return;
        var synthetic = new CatalogApp
        {
            Id = item.CatalogAppId ?? $"lib_{item.Id}",
            Name = item.Name,
            Category = item.Category,
            IconUrl = item.IconUrl,
            Editions = [new AppEdition { Id = $"ed_{item.Id}", Title = item.EditionTitle, AppId = item.AppId, BundleId = item.BundleId }],
            PreferredAccountId = _account.Id
        };
        var dlg = new AppDetailDialog(_state, synthetic);
        DialogHelper.ShowModal(this, dlg);
    }

    private void DownloadBtn_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { Tag: AccountLibraryItem item }) return;
        Close();
        _state.DownloadFromAppStore(
            displayName: item.Name,
            cacheIconKey: item.CatalogAppId ?? $"lib_{item.Id}",
            appId: item.AppId,
            bundleId: item.BundleId,
            externalVersionId: "",
            account: _account,
            installAfter: _state.InstallAfterDownload);
    }

    private void SearchBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        _searchDebounceTimer.Stop();
        _searchDebounceTimer.Start();
    }

    private void OpenWebSync_Click(object sender, RoutedEventArgs e)
    {
        var webWin = new AppleLibraryWebWindow(_state, _account);
        DialogHelper.ShowModal(this, webWin);
        RefreshList();
    }

    private async void QuickCheckBtn_Click(object sender, RoutedEventArgs e)
    {
        var raw = (QuickCheckBox.Text ?? "").Trim();
        if (string.IsNullOrEmpty(raw)) return;

        QuickCheckBtn.IsEnabled = false;
        QuickCheckRing.Visibility = Visibility.Visible;
        QuickCheckResultIcon.Visibility = Visibility.Collapsed;

        try
        {
            bool ok = await _state.CheckManualIdentifierInLibraryAsync("", raw, _account);
            QuickCheckResultIcon.Symbol = ok ? SymbolRegular.CheckmarkCircle24 : SymbolRegular.DismissCircle24;
            QuickCheckResultIcon.Foreground = (Brush)FindResource(ok ? "KoffiSuccessBrush" : "KoffiDangerBrush");
            QuickCheckResultIcon.Visibility = Visibility.Visible;
            RefreshList();
        }
        catch (Exception ex)
        {
            _state.Log($"Ошибка проверки ID: {ex.Message}");
        }
        finally
        {
            QuickCheckRing.Visibility = Visibility.Collapsed;
            QuickCheckBtn.IsEnabled = true;
        }
    }
}
