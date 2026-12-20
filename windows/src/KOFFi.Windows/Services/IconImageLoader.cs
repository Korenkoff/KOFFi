using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace KOFFi.Windows.Services;

/// <summary>
/// Thread-safe O(1) LRU cache of frozen ImageBrush instances (decoded off-UI-thread at 96px with BitmapCacheOption.OnLoad
/// and concurrency-limited to 4 workers so fast 120 FPS virtualized scrolling never blocks the WPF UI thread).
/// </summary>
public static class IconImageLoader
{
    private const int MaxEntries = 320;
    private static readonly object LockObj = new();
    private static readonly SemaphoreSlim DecodeLimiter = new(4, 4);
    private static readonly Dictionary<string, LinkedListNode<(string Key, ImageBrush Brush)>> Cache = new(StringComparer.OrdinalIgnoreCase);
    private static readonly LinkedList<(string Key, ImageBrush Brush)> LruOrder = new();

    public static ImageBrush? TryGetCachedBrush(string? filePath)
    {
        if (string.IsNullOrEmpty(filePath)) return null;
        lock (LockObj)
        {
            if (Cache.TryGetValue(filePath, out var existingNode))
            {
                LruOrder.Remove(existingNode);
                LruOrder.AddLast(existingNode);
                return existingNode.Value.Brush;
            }
        }
        return null;
    }

    public static async Task<ImageBrush?> LoadBrushAsync(string? filePath, CancellationToken ct = default)
    {
        if (string.IsNullOrEmpty(filePath)) return null;

        var fast = TryGetCachedBrush(filePath);
        if (fast is not null) return fast;

        await DecodeLimiter.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (ct.IsCancellationRequested) return null;
            var recheck = TryGetCachedBrush(filePath);
            if (recheck is not null) return recheck;

            return await Task.Run(() => DecodeAndCacheSync(filePath), ct).ConfigureAwait(false);
        }
        finally
        {
            DecodeLimiter.Release();
        }
    }

    private static ImageBrush? DecodeAndCacheSync(string filePath)
    {
        try
        {
            if (!File.Exists(filePath)) return null;

            byte[] bytes = File.ReadAllBytes(filePath);
            if (bytes.Length <= 100) return null;

            using var ms = new MemoryStream(bytes, writable: false);
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            bmp.DecodePixelWidth = 96;
            bmp.StreamSource = ms;
            bmp.EndInit();
            bmp.Freeze();

            var brush = new ImageBrush(bmp) { Stretch = Stretch.UniformToFill };
            RenderOptions.SetBitmapScalingMode(brush, BitmapScalingMode.HighQuality);
            brush.Freeze();

            lock (LockObj)
            {
                if (Cache.TryGetValue(filePath, out var raceNode))
                {
                    LruOrder.Remove(raceNode);
                    var fresh = new LinkedListNode<(string, ImageBrush)>((filePath, brush));
                    LruOrder.AddLast(fresh);
                    Cache[filePath] = fresh;
                }
                else
                {
                    var node = new LinkedListNode<(string, ImageBrush)>((filePath, brush));
                    LruOrder.AddLast(node);
                    Cache[filePath] = node;

                    while (LruOrder.Count > MaxEntries)
                    {
                        var oldest = LruOrder.First!;
                        LruOrder.RemoveFirst();
                        Cache.Remove(oldest.Value.Key);
                    }
                }
            }

            return brush;
        }
        catch
        {
            return null;
        }
    }

    public static void Clear()
    {
        lock (LockObj)
        {
            Cache.Clear();
            LruOrder.Clear();
        }
    }
}
