using KOFFi.Core.Models;
using KOFFi.Core.Services;

namespace KOFFi.Core.State;

public sealed partial class AppState
{
    public long TotalLocalIpasSizeBytes => LocalIpas.Sum(f => f.FileSizeBytes);
    public string FormattedTotalLocalIpasSize => ByteSizeFormatter.FormatFileSize(TotalLocalIpasSizeBytes);

    /// <summary>
    /// O(1) dictionary-indexed lookup for local .ipa by Bundle ID (always keeps newest semantic version).
    /// </summary>
    public LocalIpaFile? ExistingLocalIpa(string bundleId)
    {
        if (string.IsNullOrEmpty(bundleId)) return null;

        if (CachedLocalIpaByBundleId is null)
        {
            var map = new Dictionary<string, LocalIpaFile>(StringComparer.OrdinalIgnoreCase);
            foreach (var f in LocalIpas)
            {
                var key = f.BundleId.Trim();
                if (string.IsNullOrEmpty(key)) continue;
                if (!map.TryGetValue(key, out var prev) ||
                    CatalogParser.IsNewerVersion(f.Version, prev.Version) ||
                    (!CatalogParser.IsNewerVersion(prev.Version, f.Version) && f.ModifiedDate > prev.ModifiedDate))
                {
                    map[key] = f;
                }
            }
            CachedLocalIpaByBundleId = map;
        }

        return CachedLocalIpaByBundleId.GetValueOrDefault(bundleId.Trim());
    }

    /// <summary>
    /// Groups .ipa files by Bundle ID and returns older duplicates, keeping the newest semantic version
    /// (with ModifiedDate used strictly as a tie-breaker when semantic versions are equal).
    /// </summary>
    public static List<LocalIpaFile> FindOldDuplicateIpas(IEnumerable<LocalIpaFile> source)
    {
        var groups = new Dictionary<string, List<LocalIpaFile>>(StringComparer.OrdinalIgnoreCase);
        foreach (var file in source)
        {
            var key = file.BundleId.Trim();
            if (string.IsNullOrEmpty(key)) continue;
            if (!groups.TryGetValue(key, out var list))
            {
                list = [];
                groups[key] = list;
            }
            list.Add(file);
        }

        var duplicates = new List<LocalIpaFile>();
        foreach (var items in groups.Values)
        {
            if (items.Count <= 1) continue;
            items.Sort((a, b) =>
            {
                if (ReferenceEquals(a, b)) return 0;
                if (CatalogParser.IsNewerVersion(a.Version, b.Version)) return -1;
                if (CatalogParser.IsNewerVersion(b.Version, a.Version)) return 1;
                int dateCmp = b.ModifiedDate.CompareTo(a.ModifiedDate);
                if (dateCmp != 0) return dateCmp;
                return string.Compare(a.Path, b.Path, StringComparison.OrdinalIgnoreCase);
            });
            duplicates.AddRange(items.Skip(1));
        }
        return duplicates;
    }

    public List<LocalIpaFile> OldDuplicateLocalIpas() => FindOldDuplicateIpas(LocalIpas);

    public void TrashOldDuplicateIpas()
    {
        var old = OldDuplicateLocalIpas();
        if (old.Count == 0)
        {
            StatusText = "Старых дубликатов не найдено";
            return;
        }

        long freedBytes = 0;
        int removedCount = 0;
        foreach (var file in old)
        {
            if (Platform.MoveToTrash(file.Path))
            {
                freedBytes += file.FileSizeBytes;
                removedCount++;
                LocalIpas.Remove(file);
                var tr = TransferQueue.FirstOrDefault(t => t.IpaPath == file.Path);
                if (tr is not null) TransferQueue.Remove(tr);
                LocalIpaCache.Remove(file.Path);
            }
        }

        InvalidateLocalIpaIndex();
        SaveLocalIpaCache();
        LocalLibraryChanged?.Invoke();
        OnPropertyChanged(nameof(TotalLocalIpasSizeBytes));
        OnPropertyChanged(nameof(FormattedTotalLocalIpasSize));

        var freedStr = ByteSizeFormatter.FormatFileSize(freedBytes);
        StatusText = removedCount > 0
            ? $"Удалено дубликатов: {removedCount} (освобождено {freedStr})"
            : "Не удалось удалить старые копии — проверьте права доступа";
    }

    public async Task ScanLocalLibraryAsync()
    {
        if (Interlocked.CompareExchange(ref IsScanningLibraryFlag, 1, 0) != 0)
        {
            NeedsRescanLibrary = true;
            return;
        }

        await Platform.InvokeOnUIAsync(() => IsScanningLibrary = true).ConfigureAwait(false);
        try
        {
            do
            {
                NeedsRescanLibrary = false;
                var (dir, existingCache) = await Platform.InvokeOnUIAsync(() =>
                    (DownloadsDir, new Dictionary<string, LocalIpaFile>(LocalIpaCache, StringComparer.OrdinalIgnoreCase)))
                    .ConfigureAwait(false);

                var (found, nextCache, cacheChanged) = await Task.Run(async () =>
                {
                    if (!Directory.Exists(dir))
                        return (new List<LocalIpaFile>(), new Dictionary<string, LocalIpaFile>(StringComparer.OrdinalIgnoreCase), existingCache.Count > 0);

                    string[] files;
                    try
                    {
                        files = Directory.GetFiles(dir, "*.ipa", SearchOption.TopDirectoryOnly);
                    }
                    catch
                    {
                        return (new List<LocalIpaFile>(), new Dictionary<string, LocalIpaFile>(StringComparer.OrdinalIgnoreCase), existingCache.Count > 0);
                    }

                    var foundItems = new List<LocalIpaFile>();
                    var next = new Dictionary<string, LocalIpaFile>(StringComparer.OrdinalIgnoreCase);
                    var toInspect = new List<(string Path, DateTimeOffset ModDate)>();

                    foreach (var path in files)
                    {
                        var fileName = Path.GetFileName(path);
                        if (fileName.StartsWith('.') || fileName.EndsWith(".part.ipa", StringComparison.OrdinalIgnoreCase))
                            continue;

                        FileInfo fi;
                        try { fi = new FileInfo(path); }
                        catch { continue; }

                        var modDate = new DateTimeOffset(fi.LastWriteTimeUtc, TimeSpan.Zero);
                        var size = fi.Length;

                        if (existingCache.TryGetValue(path, out var cached) &&
                            cached.FileSizeBytes == size &&
                            Math.Abs((cached.ModifiedDate - modDate).TotalSeconds) < 1.0)
                        {
                            foundItems.Add(cached);
                            next[path] = cached;
                        }
                        else
                        {
                            toInspect.Add((path, modDate));
                        }
                    }

                    bool changed = next.Count != existingCache.Count || toInspect.Count > 0;
                    var listLock = new object();

                    await Parallel.ForEachAsync(toInspect, new ParallelOptions { MaxDegreeOfParallelism = 4 }, (entry, _) =>
                    {
                        var info = IpaInspector.Inspect(entry.Path, checkDrm: false);
                        var item = new LocalIpaFile
                        {
                            Path = entry.Path,
                            FileName = Path.GetFileName(entry.Path),
                            AppName = info.Name,
                            BundleId = info.BundleId,
                            Version = info.Version,
                            MinOS = info.MinOS,
                            FileSizeBytes = info.FileSizeBytes,
                            ModifiedDate = entry.ModDate
                        };
                        lock (listLock)
                        {
                            foundItems.Add(item);
                            next[item.Path] = item;
                            changed = true;
                        }
                        return ValueTask.CompletedTask;
                    }).ConfigureAwait(false);

                    foundItems.Sort((a, b) => b.ModifiedDate.CompareTo(a.ModifiedDate));
                    return (foundItems, next, changed);
                }).ConfigureAwait(false);

                Platform.InvokeOnUI(() =>
                {
                    LocalIpaCache = nextCache;
                    LocalIpas.Clear();
                    foreach (var item in found) LocalIpas.Add(item);
                    InvalidateLocalIpaIndex();
                    if (cacheChanged) SaveLocalIpaCache();
                    OnPropertyChanged(nameof(TotalLocalIpasSizeBytes));
                    OnPropertyChanged(nameof(FormattedTotalLocalIpasSize));
                    LocalLibraryChanged?.Invoke();
                });
            } while (NeedsRescanLibrary);
        }
        finally
        {
            Volatile.Write(ref IsScanningLibraryFlag, 0);
            Platform.InvokeOnUI(() => IsScanningLibrary = false);
        }
    }

    public void MoveLocalIpaToTrash(LocalIpaFile file)
    {
        if (!Platform.MoveToTrash(file.Path))
        {
            StatusText = $"Не удалось удалить «{file.FileName}» — проверьте права доступа";
            return;
        }

        LocalIpas.Remove(file);
        var tr = TransferQueue.FirstOrDefault(t => t.IpaPath == file.Path);
        if (tr is not null) TransferQueue.Remove(tr);
        LocalIpaCache.Remove(file.Path);
        InvalidateLocalIpaIndex();
        SaveLocalIpaCache();
        OnPropertyChanged(nameof(TotalLocalIpasSizeBytes));
        OnPropertyChanged(nameof(FormattedTotalLocalIpasSize));
        LocalLibraryChanged?.Invoke();
        StatusText = $"Файл «{file.FileName}» перемещён в Корзину";
    }
}
