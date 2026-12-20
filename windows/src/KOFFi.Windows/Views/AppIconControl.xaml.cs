using System.Windows;
using System.Windows.Controls;
using KOFFi.Core.Models;
using KOFFi.Core.Services;
using KOFFi.Windows.Services;
using Wpf.Ui.Controls;

namespace KOFFi.Windows.Views;

public partial class AppIconControl : UserControl
{
    private string? _boundKey;
    private IconService? _iconService;
    private Action? _lastRequestLoad;
    private CancellationTokenSource? _decodeCts;
    private int _bindGeneration;
    private bool _isAttached;

    public AppIconControl()
    {
        InitializeComponent();
        Loaded += OnLoaded;
        Unloaded += OnUnloaded;
    }

    public double IconSize
    {
        get => Width;
        set
        {
            Width = value;
            Height = value;
            var radiusVal = Math.Round(value * 0.22);
            var radius = new CornerRadius(radiusVal);
            FallbackBorder.CornerRadius = radius;
            ImageBorder.CornerRadius = radius;
            FallbackIcon.FontSize = Math.Max(14, Math.Round(value * 0.44));
        }
    }

    public void BindCatalogApp(CatalogApp app, IconService icons)
    {
        SetFallbackForCategory(app.Category);
        BindKey(app.Id, icons, () => icons.RequestForCatalogApp(app));
    }

    public void BindLocalIpa(LocalIpaFile file, IconService icons)
    {
        FallbackIcon.Symbol = SymbolRegular.Archive24;
        BindKey(file.IconCacheKey, icons, () => icons.RequestForLocalIpa(file));
    }

    public void BindIdentifier(string cacheKey, string appId, string bundleId, string name, string? iconUrl, IconService icons)
    {
        FallbackIcon.Symbol = SymbolRegular.Apps24;
        BindKey(cacheKey, icons, () => icons.RequestForIdentifier(cacheKey, appId, bundleId, name, iconUrl));
    }

    private void SetFallbackForCategory(string category)
    {
        var cat = (category ?? "").ToLowerInvariant();
        if (cat.Contains("банк") || cat.Contains("финанс")) FallbackIcon.Symbol = SymbolRegular.BuildingBank24;
        else if (cat.Contains("игр")) FallbackIcon.Symbol = SymbolRegular.Games24;
        else if (cat.Contains("связ") || cat.Contains("соц") || cat.Contains("мессендж")) FallbackIcon.Symbol = SymbolRegular.Chat24;
        else if (cat.Contains("сервис") || cat.Contains("транспорт")) FallbackIcon.Symbol = SymbolRegular.Sparkle24;
        else FallbackIcon.Symbol = SymbolRegular.Apps24;
    }

    private void BindKey(string key, IconService icons, Action requestLoad)
    {
        if (_boundKey == key && ReferenceEquals(_iconService, icons) && ImageBorder.Visibility == Visibility.Visible)
        {
            Attach();
            return;
        }

        CancelPendingDecode();
        Detach();

        _boundKey = key;
        _iconService = icons;
        _lastRequestLoad = requestLoad;
        int myGen = ++_bindGeneration;
        Attach();

        var cachedPath = icons.TryGetCachedPath(key);
        if (cachedPath is not null)
        {
            // O(1) zero-I/O RAM hit during virtualized cell recycling
            var memBrush = IconImageLoader.TryGetCachedBrush(cachedPath);
            if (memBrush is not null)
            {
                ImageBorder.Background = memBrush;
                ImageBorder.Visibility = Visibility.Visible;
                FallbackBorder.Visibility = Visibility.Collapsed;
                return;
            }

            ShowFallback();
            _ = ApplyImageFromDiskAsync(cachedPath, myGen, requestLoad);
        }
        else
        {
            ShowFallback();
            requestLoad();
        }
    }

    private void ShowFallback()
    {
        ImageBorder.Background = null;
        ImageBorder.Visibility = Visibility.Collapsed;
        FallbackBorder.Visibility = Visibility.Visible;
    }

    private async Task ApplyImageFromDiskAsync(string filePath, int expectedGen, Action? fallbackNetworkLoad)
    {
        var cts = new CancellationTokenSource();
        _decodeCts = cts;

        try
        {
            var brush = await IconImageLoader.LoadBrushAsync(filePath, cts.Token);
            if (cts.IsCancellationRequested || _bindGeneration != expectedGen)
                return;

            if (brush is not null)
            {
                ImageBorder.Background = brush;
                ImageBorder.Visibility = Visibility.Visible;
                FallbackBorder.Visibility = Visibility.Collapsed;
            }
            else
            {
                // Stale disk index entry (file externally deleted or corrupted) -> invalidate and fetch
                _iconService?.InvalidateCachedEntry(filePath);
                fallbackNetworkLoad?.Invoke();
            }
        }
        catch (OperationCanceledException)
        {
            // Cell scrolled out of view before decode started — zero wasted work
        }
    }

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        if (_iconService is null || string.IsNullOrEmpty(_boundKey)) return;
        Attach();
        if (ImageBorder.Visibility != Visibility.Visible)
        {
            var cachedPath = _iconService.TryGetCachedPath(_boundKey);
            if (cachedPath is not null)
            {
                var memBrush = IconImageLoader.TryGetCachedBrush(cachedPath);
                if (memBrush is not null)
                {
                    ImageBorder.Background = memBrush;
                    ImageBorder.Visibility = Visibility.Visible;
                    FallbackBorder.Visibility = Visibility.Collapsed;
                }
                else
                {
                    _ = ApplyImageFromDiskAsync(cachedPath, _bindGeneration, _lastRequestLoad);
                }
            }
            else
            {
                _lastRequestLoad?.Invoke();
            }
        }
    }

    private void OnIconReady(string key, string path)
    {
        if (key == _boundKey)
        {
            CancelPendingDecode();
            int myGen = ++_bindGeneration;
            _ = ApplyImageFromDiskAsync(path, myGen, fallbackNetworkLoad: null);
        }
    }

    private void OnCacheCleared()
    {
        CancelPendingDecode();
        ShowFallback();
    }

    private void OnUnloaded(object sender, RoutedEventArgs e)
    {
        CancelPendingDecode();
        Detach();
    }

    private void CancelPendingDecode()
    {
        if (_decodeCts is not null)
        {
            try { _decodeCts.Cancel(); } catch { }
            _decodeCts.Dispose();
            _decodeCts = null;
        }
    }

    private void Attach()
    {
        if (_iconService is not null && !_isAttached)
        {
            _iconService.IconReady += OnIconReady;
            _iconService.CacheCleared += OnCacheCleared;
            _isAttached = true;
        }
    }

    private void Detach()
    {
        if (_iconService is not null && _isAttached)
        {
            _iconService.IconReady -= OnIconReady;
            _iconService.CacheCleared -= OnCacheCleared;
            _isAttached = false;
        }
    }
}
