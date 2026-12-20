using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using KOFFi.Core.Models;
using KOFFi.Core.State;
using Wpf.Ui.Appearance;
using Wpf.Ui.Controls;
using TextBlock = System.Windows.Controls.TextBlock;

namespace KOFFi.Windows.Views.Dialogs;

public partial class AppDetailDialog : FluentWindow
{
    private readonly AppState _state;
    private readonly CatalogApp _app;

    private string _selectedEditionId;
    private Guid? _selectedAccountId;
    private List<AppVersionItem> _versions = [];
    private bool _isLoadingVersions;
    private bool _isLoadingMeta;
    private CancellationTokenSource? _inspectCts;

    private sealed record AccountChoice(AppleAccountProfile Profile)
    {
        public override string ToString() => $"{Profile.Label} [{Profile.Region}]";
    }

    private sealed record VersionChoice(string VersionId, string Label)
    {
        public override string ToString() => Label;
    }

    public AppDetailDialog(AppState state, CatalogApp app)
    {
        InitializeComponent();

        _state = state;
        _app = app;

        HeaderIcon.BindCatalogApp(app, state.Icons);
        AppNameText.Text = app.Name;
        AppMetaText.Text = $"{app.Category} • Сборок в базе: {app.Editions.Count}";

        InstallAfterToggle.IsChecked = state.InstallAfterDownload;
        DownloadBtn.Content = state.Devices.Count == 0 ? "Скачать выбранное" : "Установить выбранное";

        _selectedAccountId = app.PreferredAccountId ?? state.ActiveAccountId;
        if (state.Accounts.Count == 0)
        {
            AccountRow.Visibility = Visibility.Collapsed;
        }
        else
        {
            foreach (var acc in state.Accounts)
            {
                var choice = new AccountChoice(acc);
                AccountCombo.Items.Add(choice);
                if (acc.Id == _selectedAccountId) AccountCombo.SelectedItem = choice;
            }
            if (AccountCombo.SelectedItem is null && AccountCombo.Items.Count > 0)
            {
                AccountCombo.SelectedIndex = 0;
                if (AccountCombo.SelectedItem is AccountChoice firstChoice)
                {
                    _selectedAccountId = firstChoice.Profile.Id;
                }
            }
        }

        var ownedEd = app.Editions.FirstOrDefault(e => state.GetOwnershipState(_selectedAccountId, e) == OwnershipCheckState.Owned);
        _selectedEditionId = ownedEd?.Id ?? app.Editions.FirstOrDefault()?.Id ?? "";

        Closing += (_, _) => _inspectCts?.Cancel();
        Loaded += (_, _) =>
        {
            if (ownedEd is not null)
            {
                _ = InspectSingleEditionAsync();
            }
        };
        RebuildEditionsUI();
        UpdateVersionSectionUI();
    }

    private AppEdition? CurrentEdition =>
        _app.Editions.FirstOrDefault(e => e.Id == _selectedEditionId) ?? _app.Editions.FirstOrDefault();

    private AppleAccountProfile? TargetAccount =>
        _state.Accounts.FirstOrDefault(a => a.Id == _selectedAccountId)
        ?? _state.ActiveAccount;

    private void AccountCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (AccountCombo.SelectedItem is not AccountChoice choice) return;
        if (_selectedAccountId == choice.Profile.Id) return;

        _inspectCts?.Cancel();
        _isLoadingVersions = false;
        _isLoadingMeta = false;
        _selectedAccountId = choice.Profile.Id;
        _versions = [];

        var ownedForNewAcc = _app.Editions.FirstOrDefault(ed => _state.GetOwnershipState(_selectedAccountId, ed) == OwnershipCheckState.Owned);
        if (ownedForNewAcc is not null)
        {
            _selectedEditionId = ownedForNewAcc.Id;
        }

        var existing = _state.Catalog.FirstOrDefault(a => a.Id == _app.Id);
        if (existing is not null)
        {
            existing.PreferredAccountId = _selectedAccountId;
            _state.SaveCatalog();
        }

        RebuildEditionsUI();
        UpdateVersionSectionUI();

        if (ownedForNewAcc is not null)
        {
            _ = InspectSingleEditionAsync();
        }
    }

    private void RebuildEditionsUI()
    {
        EditionsPanel.Children.Clear();
        var successBrush = (Brush)FindResource("KoffiSuccessBrush");
        var successBg = (Brush)FindResource("KoffiSuccessBgBrush");
        var dangerBrush = (Brush)FindResource("KoffiDangerBrush");
        var accentBrush = (Brush)FindResource("KoffiAccentBrush");
        var accentBg = (Brush)FindResource("KoffiAccentBgBrush");
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");
        var cardBg = (Brush)FindResource("CardBackgroundFillColorDefaultBrush");
        var cardStroke = (Brush)FindResource("CardStrokeColorDefaultBrush");

        for (int i = 0; i < _app.Editions.Count; i++)
        {
            var ed = _app.Editions[i];
            bool selected = ed.Id == (CurrentEdition?.Id ?? "");
            var ownState = _state.GetOwnershipState(TargetAccount?.Id, ed);

            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var left = new StackPanel();
            var titleRow = new StackPanel { Orientation = Orientation.Horizontal };
            titleRow.Children.Add(new TextBlock
            {
                Text = ed.Title,
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center
            });

            if (ed.IsAvailableInStore)
            {
                titleRow.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(99),
                    Padding = new Thickness(7, 1, 7, 1),
                    Margin = new Thickness(6, 0, 0, 0),
                    Background = successBg,
                    Child = new TextBlock { Text = "В App Store", FontSize = 10.5, FontWeight = FontWeights.SemiBold, Foreground = successBrush }
                });
            }
            else if (i == 0)
            {
                titleRow.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(99),
                    Padding = new Thickness(7, 1, 7, 1),
                    Margin = new Thickness(6, 0, 0, 0),
                    Background = accentBg,
                    Child = new TextBlock { Text = "Новейшая", FontSize = 10.5, FontWeight = FontWeights.SemiBold, Foreground = accentBrush }
                });
            }

            left.Children.Add(titleRow);
            left.Children.Add(new TextBlock
            {
                Text = ed.DetailSubtitle,
                FontSize = 11,
                Foreground = secondaryBrush,
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(0, 2, 8, 0)
            });
            Grid.SetColumn(left, 0);

            UIElement rightBadge = ownState switch
            {
                OwnershipCheckState.Checking => new ProgressRing { Width = 16, Height = 16, IsIndeterminate = true },
                OwnershipCheckState.Owned => MakeBadge(SymbolRegular.CheckmarkCircle20, "В библиотеке", successBrush),
                OwnershipCheckState.NotOwned => MakeBadge(SymbolRegular.DismissCircle20, "Не найдено", dangerBrush),
                _ => new SymbolIcon
                {
                    Symbol = selected ? SymbolRegular.RadioButton24 : SymbolRegular.Circle24,
                    Foreground = selected ? accentBrush : secondaryBrush,
                    FontSize = 16,
                    VerticalAlignment = VerticalAlignment.Center
                }
            };
            Grid.SetColumn(rightBadge, 1);

            grid.Children.Add(left);
            grid.Children.Add(rightBadge);

            var border = new Border
            {
                Child = grid,
                Padding = new Thickness(12, 10, 12, 10),
                CornerRadius = new CornerRadius(12),
                Margin = new Thickness(0, 0, 0, 8),
                Background = selected ? accentBg : cardBg,
                BorderBrush = selected ? accentBrush : cardStroke,
                BorderThickness = new Thickness(selected ? 1.2 : 1.0),
                Cursor = System.Windows.Input.Cursors.Hand
            };

            border.MouseLeftButtonUp += (_, _) =>
            {
                _inspectCts?.Cancel();
                _isLoadingVersions = false;
                _isLoadingMeta = false;
                _selectedEditionId = ed.Id;
                _versions = [];
                RebuildEditionsUI();
                UpdateVersionSectionUI();
                if (_state.GetOwnershipState(TargetAccount?.Id, ed) == OwnershipCheckState.Unknown)
                {
                    _ = InspectSingleEditionAsync();
                }
            };

            EditionsPanel.Children.Add(border);
        }
    }

    private static StackPanel MakeBadge(SymbolRegular sym, string text, Brush brush)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        sp.Children.Add(new SymbolIcon { Symbol = sym, Foreground = brush, FontSize = 15, Margin = new Thickness(0, 0, 4, 0) });
        sp.Children.Add(new TextBlock { Text = text, FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = brush, VerticalAlignment = VerticalAlignment.Center });
        return sp;
    }

    private void UpdateVersionSectionUI()
    {
        var acc = TargetAccount;
        var ed = CurrentEdition;
        var successBrush = (Brush)FindResource("KoffiSuccessBrush");
        var dangerBrush = (Brush)FindResource("KoffiDangerBrush");
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");
        var warningBrush = (Brush)FindResource("KoffiWarningBrush");

        MetaLoadingPanel.Visibility = _isLoadingMeta ? Visibility.Visible : Visibility.Collapsed;
        VersionsLoadingRing.Visibility = _isLoadingVersions ? Visibility.Visible : Visibility.Collapsed;
        CheckVersionsBtn.Visibility = !_isLoadingVersions && acc is not null ? Visibility.Visible : Visibility.Collapsed;
        CheckVersionsBtn.Content = _versions.Count == 0 ? "Проверить / загрузить версии" : "Обновить версии";

        if (acc is null)
        {
            OwnershipStatusIcon.Symbol = SymbolRegular.Warning20;
            OwnershipStatusIcon.Foreground = warningBrush;
            OwnershipStatusIcon.Visibility = Visibility.Visible;
            OwnershipStatusText.Text = "Войдите в Apple Account, чтобы проверять наличие в библиотеке.";
            OwnershipStatusText.Foreground = warningBrush;
            VersionPickerRow.Visibility = Visibility.Collapsed;
            return;
        }

        var own = ed is null ? OwnershipCheckState.Unknown : _state.GetOwnershipState(acc.Id, ed);
        switch (own)
        {
            case OwnershipCheckState.Owned:
                var countSuffix = _versions.Count > 0 ? $" • версий: {_versions.Count}" : "";
                OwnershipStatusIcon.Symbol = SymbolRegular.CheckmarkCircle20;
                OwnershipStatusIcon.Foreground = successBrush;
                OwnershipStatusIcon.Visibility = Visibility.Visible;
                OwnershipStatusText.Text = $"Найдено в библиотеке «{acc.Label}»{countSuffix}";
                OwnershipStatusText.Foreground = successBrush;
                break;
            case OwnershipCheckState.NotOwned:
                OwnershipStatusIcon.Symbol = SymbolRegular.DismissCircle20;
                OwnershipStatusIcon.Foreground = dangerBrush;
                OwnershipStatusIcon.Visibility = Visibility.Visible;
                OwnershipStatusText.Text = $"В библиотеке «{acc.Label}» не найдено — выберите другой клон или переключите аккаунт.";
                OwnershipStatusText.Foreground = dangerBrush;
                break;
            case OwnershipCheckState.Checking:
                OwnershipStatusIcon.Visibility = Visibility.Collapsed;
                OwnershipStatusText.Text = $"Проверяем наличие в библиотеке «{acc.Label}»...";
                OwnershipStatusText.Foreground = secondaryBrush;
                break;
            default:
                OwnershipStatusIcon.Visibility = Visibility.Collapsed;
                OwnershipStatusText.Text = "Нажмите «Проверить / загрузить версии» или синхронизируйте покупки в разделе «Аккаунты → Библиотека».";
                OwnershipStatusText.Foreground = secondaryBrush;
                break;
        }

        if (own == OwnershipCheckState.Owned && _versions.Count > 0)
        {
            var prevSelected = (VersionCombo.SelectedItem as VersionChoice)?.VersionId ?? "";
            VersionCombo.Items.Clear();
            var latest = new VersionChoice("", "Последняя доступная");
            VersionCombo.Items.Add(latest);
            VersionChoice? toSelect = latest;
            foreach (var v in _versions)
            {
                var item = new VersionChoice(v.VersionId, v.PickerLabel);
                VersionCombo.Items.Add(item);
                if (v.VersionId == prevSelected) toSelect = item;
            }
            VersionCombo.SelectedItem = toSelect;
            VersionPickerRow.Visibility = Visibility.Visible;
        }
        else
        {
            VersionPickerRow.Visibility = Visibility.Collapsed;
        }
    }

    private void CheckVersionsBtn_Click(object sender, RoutedEventArgs e) => _ = InspectSingleEditionAsync();

    private async Task InspectSingleEditionAsync()
    {
        var ed = CurrentEdition;
        var acc = TargetAccount;
        if (ed is null || acc is null || !acc.HasStoredToken) return;

        _inspectCts?.Cancel();
        var cts = new CancellationTokenSource();
        _inspectCts = cts;
        var targetEdId = ed.Id;

        _isLoadingVersions = true;
        _isLoadingMeta = false;
        _versions = [];
        RebuildEditionsUI();
        UpdateVersionSectionUI();

        try
        {
            var (_, versions) = await _state.CheckEditionInAccountLibraryAsync(_app, ed, acc, cts.Token);
            if (cts.IsCancellationRequested || _selectedEditionId != targetEdId) return;

            _versions = versions;
            _isLoadingVersions = false;
            RebuildEditionsUI();
            UpdateVersionSectionUI();

            if (versions.Count == 0) return;

            _isLoadingMeta = true;
            UpdateVersionSectionUI();

            var meta = await _state.ResolveVersionMetadataAsync(ed, versions.Select(v => v.VersionId).ToList(), acc, cts.Token);
            if (cts.IsCancellationRequested || _selectedEditionId != targetEdId) return;

            foreach (var v in _versions)
            {
                if (meta.TryGetValue(v.VersionId, out var info))
                {
                    v.DisplayVersion = info.DisplayVersion;
                    v.ReleaseDate = info.ReleaseDate;
                }
            }
        }
        catch (OperationCanceledException)
        {
            // Ignore expected cancellation when switching editions or closing dialog
        }
        catch (Exception ex)
        {
            _state.Log($"Ошибка загрузки версий {ed.AppId}: {ex.Message}");
        }
        finally
        {
            if (_inspectCts == cts)
            {
                _isLoadingVersions = false;
                _isLoadingMeta = false;
                RebuildEditionsUI();
                UpdateVersionSectionUI();
            }
        }
    }

    private void InstallAfterToggle_Changed(object sender, RoutedEventArgs e)
    {
        _state.InstallAfterDownload = InstallAfterToggle.IsChecked == true;
    }

    private void DownloadBtn_Click(object sender, RoutedEventArgs e)
    {
        var ed = CurrentEdition;
        if (ed is null) return;
        var acc = TargetAccount;
        if (acc is null)
        {
            Close();
            _state.RequestOpenLogin(null);
            return;
        }

        var selectedVersionId = (VersionCombo.SelectedItem as VersionChoice)?.VersionId ?? "";
        Close();
        _state.DownloadFromAppStore(
            displayName: $"{_app.Name} ({ed.Title})",
            cacheIconKey: _app.Id,
            appId: ed.AppId,
            bundleId: ed.BundleId,
            externalVersionId: selectedVersionId,
            account: acc,
            installAfter: _state.InstallAfterDownload);
    }
}
