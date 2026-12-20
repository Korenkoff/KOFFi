using System.Collections.Specialized;
using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using KOFFi.Core.Models;
using KOFFi.Core.State;
using KOFFi.Windows.Services;
using KOFFi.Windows.Views.Dialogs;
using Wpf.Ui.Controls;
using TextBlock = System.Windows.Controls.TextBlock;

namespace KOFFi.Windows.Views.Pages;

public partial class StorePage : UserControl
{
    private readonly AppState _state;
    private readonly DispatcherTimer _searchDebounceTimer;
    private bool _syncingControls;

    public sealed record StoreCardItem(CatalogApp App, bool IsOwned, string ActionLabel)
    {
        public bool HasMultipleEditions => App.Editions.Count > 1;
    }

    public sealed record StoreCardPair(StoreCardItem Left, StoreCardItem? Right);

    private sealed record SortChoice(StoreSortOption Option)
    {
        public override string ToString() => Option.GetTitle();
    }

    public StorePage(AppState state)
    {
        InitializeComponent();
        _state = state;

        _searchDebounceTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(140) };
        _searchDebounceTimer.Tick += (_, _) =>
        {
            _searchDebounceTimer.Stop();
            RefreshCatalogList();
        };

        foreach (var opt in Enum.GetValues<StoreSortOption>())
        {
            SortCombo.Items.Add(new SortChoice(opt));
        }
        SortCombo.SelectedIndex = 0;

        _state.PropertyChanged += OnStatePropertyChanged;
        _state.CatalogChanged += RefreshAll;
        _state.OwnershipChanged += RefreshCatalogList;
        _state.AccountsChanged += RefreshBannersAndGrid;
        _state.DevicesChanged += RefreshCatalogList;
        _state.SearchResults.CollectionChanged += OnSearchResultsChanged;

        RefreshAll();
    }

    private void OnSearchResultsChanged(object? sender, NotifyCollectionChangedEventArgs e) => RefreshSearchResults();

    private void OnStatePropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(AppState.StoreSearchQuery):
                UpdateSearchControls();
                _searchDebounceTimer.Stop();
                _searchDebounceTimer.Start();
                break;
            case nameof(AppState.IsSearchingStore):
                UpdateSearchControls();
                break;
            case nameof(AppState.IsSyncingCatalog):
                SyncCatalogBtn.IsEnabled = !_state.IsSyncingCatalog;
                break;
            case nameof(AppState.SelectedStoreCategory):
                RebuildCategoryTabs();
                RefreshCatalogList();
                break;
            case nameof(AppState.StoreFilter):
            case nameof(AppState.StoreSort):
                RefreshCatalogList();
                break;
            case nameof(AppState.HasMissingRequiredTools):
                RefreshBanners();
                break;
        }
    }

    private void RefreshAll()
    {
        RebuildCategoryTabs();
        RefreshBanners();
        UpdateSearchControls();
        RefreshSearchResults();
        RefreshCatalogList();
    }

    private void RefreshBannersAndGrid()
    {
        RefreshBanners();
        RefreshCatalogList();
    }

    private void RefreshBanners()
    {
        var missing = _state.MissingRequiredTools;
        if (missing.Count > 0)
        {
            MissingToolsTitle.Text = $"Не установлены движки: {string.Join(", ", missing)}";
            MissingToolsBanner.Visibility = Visibility.Visible;
        }
        else
        {
            MissingToolsBanner.Visibility = Visibility.Collapsed;
        }

        LoginBanner.Visibility = _state.Accounts.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateSearchControls()
    {
        var q = (_state.StoreSearchQuery ?? "").Trim();
        SearchingRing.Visibility = _state.IsSearchingStore ? Visibility.Visible : Visibility.Collapsed;
        SearchAppStoreBtn.Visibility = !_state.IsSearchingStore && q.Length >= 2 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void RebuildCategoryTabs()
    {
        CategoriesPanel.Children.Clear();
        foreach (var cat in _state.Categories)
        {
            bool selected = cat == _state.SelectedStoreCategory;
            var btn = new Wpf.Ui.Controls.Button
            {
                Content = cat,
                Padding = new Thickness(12, 5, 12, 5),
                FontSize = 12.5,
                Margin = new Thickness(0, 0, 5, 0),
                CornerRadius = new CornerRadius(8)
            };
            if (selected)
            {
                btn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiPrimaryButton");
            }
            else
            {
                btn.Appearance = ControlAppearance.Transparent;
            }
            btn.Click += (_, _) => _state.SelectedStoreCategory = cat;
            CategoriesPanel.Children.Add(btn);
        }
    }

    private void RefreshSearchResults()
    {
        SearchResultsGrid.Children.Clear();
        if (_state.SearchResults.Count == 0)
        {
            SearchResultsSection.Visibility = Visibility.Collapsed;
            return;
        }

        SearchResultsSection.Visibility = Visibility.Visible;
        var actionLabel = _state.Devices.Count == 0 ? "Скачать" : "Установить";
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");

        foreach (var item in _state.SearchResults)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var icon = new AppIconControl
            {
                IconSize = 42,
                Margin = new Thickness(0, 0, 12, 0)
            };
            icon.BindIdentifier($"search_{item.Id}", item.Id, item.BundleId, item.Name, item.ArtworkUrl, _state.Icons);
            Grid.SetColumn(icon, 0);

            var info = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            info.Children.Add(new TextBlock { Text = item.Name, FontSize = 13.5, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
            info.Children.Add(new TextBlock { Text = item.Subtitle, FontSize = 11.5, Foreground = secondaryBrush, TextTrimming = TextTrimming.CharacterEllipsis });
            Grid.SetColumn(info, 1);

            var btn = new Wpf.Ui.Controls.Button
            {
                Content = actionLabel,
                Padding = new Thickness(12, 5, 12, 5),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(8, 0, 0, 0)
            };
            btn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiSecondaryButton");
            btn.Click += (_, _) =>
            {
                var acc = _state.ActiveAccount;
                if (acc is null) { _state.RequestOpenLogin(null); return; }
                _state.DownloadFromAppStore(item.Name, null, item.Id, item.BundleId, "", acc, _state.InstallAfterDownload);
            };
            Grid.SetColumn(btn, 2);

            grid.Children.Add(icon);
            grid.Children.Add(info);
            grid.Children.Add(btn);
            var card = new Border { Child = grid, Margin = new Thickness(0, 0, 8, 8) };
            card.SetResourceReference(FrameworkElement.StyleProperty, "KoffiAppCardStyle");
            SearchResultsGrid.Children.Add(card);
        }
    }

    private void RefreshCatalogList()
    {
        var items = _state.DisplayedCatalog;
        CatalogCountText.Text = $" · {items.Count}";

        if (items.Count == 0)
        {
            EmptyCatalogCard.Visibility = Visibility.Visible;
            CatalogListBox.Visibility = Visibility.Collapsed;
            CatalogListBox.ItemsSource = null;
            EmptyCatalogDesc.Text = _state.StoreFilter == StoreFilterOption.OwnedInLibrary
                ? "В покупках активного аккаунта нет совпадений. Синхронизируйте библиотеку в разделе «Аккаунты» или переключите фильтр на «Все приложения»."
                : "Попробуйте изменить фильтр или нажмите «Искать в App Store» выше.";
            return;
        }

        EmptyCatalogCard.Visibility = Visibility.Collapsed;
        CatalogListBox.Visibility = Visibility.Visible;

        var actionLabel = _state.Devices.Count == 0 ? "Скачать" : "Установить";
        var ownedSet = _state.OwnedCatalogAppIds;
        var pairs = new List<StoreCardPair>((items.Count + 1) / 2);

        for (int i = 0; i < items.Count; i += 2)
        {
            var leftApp = items[i];
            var leftItem = new StoreCardItem(leftApp, ownedSet.Contains(leftApp.Id), actionLabel);

            StoreCardItem? rightItem = null;
            if (i + 1 < items.Count)
            {
                var rightApp = items[i + 1];
                rightItem = new StoreCardItem(rightApp, ownedSet.Contains(rightApp.Id), actionLabel);
            }

            pairs.Add(new StoreCardPair(leftItem, rightItem));
        }

        CatalogListBox.ItemsSource = pairs;
    }

    // Bind recycled virtualized card icons cleanly using DataContext directly
    private void AppCard_Loaded(object sender, RoutedEventArgs e)
        => BindCardIcon(sender as Border, (sender as FrameworkElement)?.DataContext);

    private void AppCard_DataContextChanged(object sender, DependencyPropertyChangedEventArgs e)
        => BindCardIcon(sender as Border, e.NewValue);

    private void BindCardIcon(Border? border, object? dataContext)
    {
        if (border is not { Child: Grid g } || dataContext is not StoreCardPair pair) return;
        var card = Grid.GetColumn(border) == 0 ? pair.Left : pair.Right;
        if (card is null) return;

        foreach (var child in g.Children)
        {
            if (child is AppIconControl icon)
            {
                icon.BindCatalogApp(card.App, _state.Icons);
                break;
            }
        }
    }

    private void OpenDetail(CatalogApp app)
    {
        var dlg = new AppDetailDialog(_state, app);
        DialogHelper.ShowModal(Window.GetWindow(this), dlg);
    }

    private void AppCardInfo_Click(object sender, MouseButtonEventArgs e)
    {
        if (sender is FrameworkElement { Tag: StoreCardItem card }) OpenDetail(card.App);
    }

    private void AppCardVersions_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: StoreCardItem card }) OpenDetail(card.App);
    }

    private void AppCardAction_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { Tag: StoreCardItem card }) return;
        var targetAcc = _state.Accounts.FirstOrDefault(a => a.Id == card.App.PreferredAccountId) ?? _state.ActiveAccount;
        if (targetAcc is null) { _state.RequestOpenLogin(null); return; }
        _state.SmartDownloadApp(card.App, targetAcc, _state.InstallAfterDownload);
    }

    private void AppCard_RightClick(object sender, MouseButtonEventArgs e)
    {
        if (sender is not Border { Tag: StoreCardItem card } border) return;
        var ctx = new ContextMenu();
        var m1 = new System.Windows.Controls.MenuItem { Header = "Выбрать клон и версию…" };
        m1.Click += (_, _) => OpenDetail(card.App);
        var m2 = new System.Windows.Controls.MenuItem { Header = "Убрать из каталога" };
        m2.Click += (_, _) => { _state.Catalog.Remove(card.App); _state.SaveCatalog(); };
        ctx.Items.Add(m1);
        ctx.Items.Add(m2);
        border.ContextMenu = ctx;
        ctx.IsOpen = true;
    }

    private void CategoriesScroll_PreviewMouseWheel(object sender, MouseWheelEventArgs e)
    {
        CategoriesScroll.ScrollToHorizontalOffset(CategoriesScroll.HorizontalOffset - e.Delta * 0.6);
        e.Handled = true;
    }

    private void CatScrollLeft_Click(object sender, RoutedEventArgs e)
        => CategoriesScroll.ScrollToHorizontalOffset(Math.Max(0, CategoriesScroll.HorizontalOffset - 200));

    private void CatScrollRight_Click(object sender, RoutedEventArgs e)
        => CategoriesScroll.ScrollToHorizontalOffset(CategoriesScroll.HorizontalOffset + 200);

    private void SortCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_syncingControls) return;
        if (SortCombo.SelectedItem is SortChoice choice)
        {
            _state.StoreSort = choice.Option;
        }
    }

    private void FilterRadio_Click(object sender, RoutedEventArgs e)
    {
        if (sender is RadioButton { Tag: string tag } && Enum.TryParse<StoreFilterOption>(tag, out var opt))
        {
            _state.StoreFilter = opt;
        }
    }

    private void SearchAppStoreBtn_Click(object sender, RoutedEventArgs e)
    {
        var q = (_state.StoreSearchQuery ?? "").Trim();
        if (!string.IsNullOrEmpty(q)) _ = _state.SearchAppStoreAsync(q);
    }

    private void ManualAddBtn_Click(object sender, RoutedEventArgs e) => _state.RequestManualAdd();
    private void SyncCatalogBtn_Click(object sender, RoutedEventArgs e) => _ = _state.SyncAllCatalogsAsync();

    private void OpenSetupWizard_Click(object sender, RoutedEventArgs e)
    {
        var wizard = new SetupWizardWindow(_state, () => RefreshBanners());
        DialogHelper.ShowModal(Window.GetWindow(this), wizard);
        RefreshBanners();
    }

    private void CopyInstallCmd_Click(object sender, RoutedEventArgs e)
    {
        Clipboard.SetText(_state.ToolsInstallCommand);
        _state.StatusText = "Команда установки скопирована в буфер обмена";
    }

    private void RecheckTools_Click(object sender, RoutedEventArgs e) => _state.DetectTools(forceReset: true);
    private void LoginBannerBtn_Click(object sender, RoutedEventArgs e) => _state.RequestOpenLogin(null);

    private void ResetFiltersBtn_Click(object sender, RoutedEventArgs e)
    {
        _syncingControls = true;
        _state.SelectedStoreCategory = "Все";
        _state.StoreFilter = StoreFilterOption.All;
        _state.StoreSort = StoreSortOption.DefaultOrder;
        _state.StoreSearchQuery = "";
        _state.SearchResults.Clear();
        FilterAllRadio.IsChecked = true;
        SortCombo.SelectedIndex = 0;
        _syncingControls = false;
        RefreshAll();
    }
}
