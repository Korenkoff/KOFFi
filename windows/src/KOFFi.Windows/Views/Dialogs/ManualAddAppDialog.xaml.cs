using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using KOFFi.Core.Models;
using KOFFi.Core.Services;
using KOFFi.Core.State;
using Wpf.Ui.Appearance;
using Wpf.Ui.Controls;

namespace KOFFi.Windows.Views.Dialogs;

public partial class ManualAddAppDialog : FluentWindow
{
    private readonly AppState _state;

    public ManualAddAppDialog(AppState state)
    {
        InitializeComponent();
        _state = state;
    }

    private void IdBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        ValidationText.Visibility = Visibility.Collapsed;
        AddBtn.IsEnabled = !string.IsNullOrWhiteSpace(IdBox.Text);
    }

    private void IdBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && AddBtn.IsEnabled) Add_Click(sender, e);
    }

    private void Cancel_Click(object sender, RoutedEventArgs e) => Close();

    private void Add_Click(object sender, RoutedEventArgs e)
    {
        var parsed = CatalogParser.ParseManualIdentifier(IdBox.Text);
        if (!parsed.HasValue)
        {
            ValidationText.Text = "Укажите корректный числовой App ID, ссылку App Store (…/id123456) или Bundle ID.";
            ValidationText.Visibility = Visibility.Visible;
            return;
        }

        var (appId, bundleId) = parsed.Value;
        var existing = _state.Catalog.FirstOrDefault(app => app.Editions.Any(ed =>
            (!string.IsNullOrEmpty(appId) && ed.AppId == appId) ||
            (!string.IsNullOrEmpty(bundleId) && string.Equals(ed.BundleId, bundleId, StringComparison.OrdinalIgnoreCase))));

        if (existing is not null)
        {
            ValidationText.Text = $"Уже есть в каталоге: «{existing.Name}».";
            ValidationText.Visibility = Visibility.Visible;
            return;
        }

        var idTag = !string.IsNullOrEmpty(appId) ? appId : bundleId;
        var trimmedName = (NameBox.Text ?? "").Trim();
        var edition = new AppEdition
        {
            Id = $"manual_{idTag}_{Guid.NewGuid():N}"[..Math.Min(32, $"manual_{idTag}_".Length + 6)],
            Title = "Добавлено вручную",
            AppId = appId,
            BundleId = bundleId
        };
        var newApp = new CatalogApp
        {
            Name = string.IsNullOrEmpty(trimmedName) ? idTag : trimmedName,
            Category = "Свои",
            Editions = [edition],
            IconSymbol = "app.badge.fill",
            AccentName = "blue"
        };

        _state.Catalog.Insert(0, newApp);
        _state.SaveCatalog();
        _state.SelectedTab = SidebarTab.Store;
        DialogResult = true;
        Close();
    }
}
