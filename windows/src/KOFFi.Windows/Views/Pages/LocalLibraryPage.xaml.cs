using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using KOFFi.Core.Models;
using KOFFi.Core.State;

namespace KOFFi.Windows.Views.Pages;

public partial class LocalLibraryPage : UserControl
{
    private readonly AppState _state;
    private readonly DispatcherTimer _searchDebounceTimer;
    private LibrarySortOption _sortOption = LibrarySortOption.Newest;

    public LocalLibraryPage(AppState state)
    {
        InitializeComponent();
        _state = state;

        _searchDebounceTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(120) };
        _searchDebounceTimer.Tick += (_, _) =>
        {
            _searchDebounceTimer.Stop();
            RefreshUI();
        };

        _state.LocalLibraryChanged += RefreshUI;
        _state.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(AppState.IsScanningLibrary)) RefreshUI();
        };

        Loaded += (_, _) => _ = _state.ScanLocalLibraryAsync();
        RefreshUI();
    }

    private void RefreshUI()
    {
        CountText.Text = $" · {_state.LocalIpas.Count}";
        TotalSizeText.Text = _state.TotalLocalIpasSizeBytes > 0 ? $"({_state.FormattedTotalLocalIpasSize})" : "";

        int dupCount = _state.OldDuplicateLocalIpas().Count;
        CleanupDuplicatesBtn.Visibility = dupCount > 0 ? Visibility.Visible : Visibility.Collapsed;
        CleanupDuplicatesBtn.Content = $"Удалить дубликаты ({dupCount})";

        ToolbarRow.Visibility = _state.LocalIpas.Count > 0 ? Visibility.Visible : Visibility.Collapsed;

        if (_state.IsScanningLibrary && _state.LocalIpas.Count == 0)
        {
            ScanningPanel.Visibility = Visibility.Visible;
            EmptyCard.Visibility = Visibility.Collapsed;
            FilesListBox.Visibility = Visibility.Collapsed;
            FilesListBox.ItemsSource = null;
            return;
        }
        ScanningPanel.Visibility = Visibility.Collapsed;

        var q = (SearchBox.Text ?? "").Trim();
        var filtered = string.IsNullOrEmpty(q)
            ? _state.LocalIpas.ToList()
            : _state.LocalIpas.Where(f =>
                f.AppName.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                f.BundleId.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                f.FileName.Contains(q, StringComparison.OrdinalIgnoreCase)).ToList();

        filtered = _sortOption switch
        {
            LibrarySortOption.Newest => filtered.OrderByDescending(f => f.ModifiedDate).ToList(),
            LibrarySortOption.Largest => filtered.OrderByDescending(f => f.FileSizeBytes).ToList(),
            LibrarySortOption.Name => filtered.OrderBy(f => f.AppName, StringComparer.CurrentCultureIgnoreCase).ToList(),
            _ => filtered
        };

        if (filtered.Count == 0)
        {
            EmptyCard.Visibility = Visibility.Visible;
            FilesListBox.Visibility = Visibility.Collapsed;
            FilesListBox.ItemsSource = null;
            EmptyTitle.Text = _state.LocalIpas.Count == 0 ? "Пока нет скачанных файлов" : "Совпадений не найдено";
            EmptySubtitle.Text = _state.LocalIpas.Count == 0
                ? "Все .ipa из Магазина, с iPhone или после подписи появятся здесь."
                : $"По запросу «{q}» файлы не найдены.";
            return;
        }

        EmptyCard.Visibility = Visibility.Collapsed;
        FilesListBox.Visibility = Visibility.Visible;
        FilesListBox.ItemsSource = filtered;
    }

    private void FileRow_Loaded(object sender, RoutedEventArgs e)
        => BindRowIcon(sender as Border, (sender as FrameworkElement)?.DataContext);

    private void FileRow_DataContextChanged(object sender, DependencyPropertyChangedEventArgs e)
        => BindRowIcon(sender as Border, e.NewValue);

    private void BindRowIcon(Border? border, object? dataContext)
    {
        if (border is not { Child: Grid g } || dataContext is not LocalIpaFile file) return;
        foreach (var child in g.Children)
        {
            if (child is AppIconControl icon)
            {
                icon.BindLocalIpa(file, _state.Icons);
                break;
            }
        }
    }

    private void SignFile_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: LocalIpaFile file })
            _state.OpenIncomingIpa(file.Path);
    }

    private void InstallFile_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: LocalIpaFile file })
            _state.InstallIpa(file.Path, file.AppName);
    }

    private void TrashFile_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: LocalIpaFile file })
            _state.MoveLocalIpaToTrash(file);
    }

    private void FileRow_RightClick(object sender, MouseButtonEventArgs e)
    {
        if (sender is not Border { Tag: LocalIpaFile file } border) return;
        var ctx = new ContextMenu();
        var mReveal = new MenuItem { Header = "Показать в Проводнике" };
        mReveal.Click += (_, _) => _state.Platform.RevealFileInExplorer(file.Path);
        var mTrash = new MenuItem { Header = "Переместить в Корзину" };
        mTrash.Click += (_, _) => _state.MoveLocalIpaToTrash(file);
        ctx.Items.Add(mReveal);
        ctx.Items.Add(mTrash);
        border.ContextMenu = ctx;
        ctx.IsOpen = true;
    }

    private void SearchBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        _searchDebounceTimer.Stop();
        _searchDebounceTimer.Start();
    }

    private void SortRadio_Click(object sender, RoutedEventArgs e)
    {
        if (sender is RadioButton { Tag: string tag } && Enum.TryParse<LibrarySortOption>(tag, out var opt))
        {
            _sortOption = opt;
            RefreshUI();
        }
    }

    private void OpenFolderBtn_Click(object sender, RoutedEventArgs e) => _state.Platform.OpenFolder(_state.DownloadsDir);
    private void RefreshBtn_Click(object sender, RoutedEventArgs e) => _ = _state.ScanLocalLibraryAsync();

    private void CleanupDuplicatesBtn_Click(object sender, RoutedEventArgs e)
    {
        int count = _state.OldDuplicateLocalIpas().Count;
        if (count == 0) return;

        var res = MessageBox.Show(
            $"Для каждого приложения с несколькими файлами .ipa останется только самая свежая семантическая версия, а {count} старых копий будут перемещены в Корзину.",
            "Удалить старые дубликаты?",
            MessageBoxButton.OKCancel,
            MessageBoxImage.Question);

        if (res == MessageBoxResult.OK)
        {
            _state.TrashOldDuplicateIpas();
        }
    }
}
