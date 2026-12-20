using System.Text.Json;
using KOFFi.Core.Models;
using KOFFi.Core.Services;

namespace KOFFi.Core.State;

public sealed partial class AppState
{
    private const int MaxCatalogMirrorBytes = 50 * 1024 * 1024; // 50 MB hard limit
    private const int MaxStoreSearchBytes = 10 * 1024 * 1024;   // 10 MB hard limit
    private static readonly HttpClient CatalogHttp = new() { Timeout = TimeSpan.FromSeconds(14) };

    public IReadOnlyList<CatalogApp> DisplayedCatalog
    {
        get
        {
            if (CachedDisplayedCatalog is not null)
                return CachedDisplayedCatalog;
            var computed = ComputeFilteredAndSortedCatalog(ActiveAccountId);
            CachedDisplayedCatalog = computed;
            return computed;
        }
    }

    public IReadOnlySet<string> OwnedCatalogAppIds
    {
        get
        {
            if (CachedOwnedCatalogAppIds is not null)
                return CachedOwnedCatalogAppIds;

            var set = new HashSet<string>(StringComparer.Ordinal);
            var fallbackAcc = ActiveAccountId;
            foreach (var app in Catalog)
            {
                var effAcc = app.PreferredAccountId ?? fallbackAcc;
                if (effAcc.HasValue && IsAppOwnedInLibrary(app, effAcc))
                {
                    set.Add(app.Id);
                }
            }
            CachedOwnedCatalogAppIds = set;
            return set;
        }
    }

    internal void RebuildCategories()
    {
        var seen = new HashSet<string>(StringComparer.Ordinal) { "Все" };
        var ordered = new List<string> { "Все" };
        string[] priority = ["Банки", "Банки РФ", "Сервисы", "Сервисы РФ", "Свои"];
        var allCats = new HashSet<string>(Catalog.Select(a => a.Category), StringComparer.Ordinal);

        foreach (var p in priority)
        {
            if (allCats.Contains(p) && seen.Add(p)) ordered.Add(p);
        }
        foreach (var c in allCats.OrderBy(x => x, StringComparer.CurrentCultureIgnoreCase))
        {
            if (seen.Add(c)) ordered.Add(c);
        }

        Categories.Clear();
        foreach (var c in ordered) Categories.Add(c);

        var idx = new Dictionary<string, string>(Catalog.Count, StringComparer.Ordinal);
        var bundleMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var app in Catalog)
        {
            var parts = new List<string> { app.Name, app.Category, app.SearchKeywords };
            foreach (var ed in app.Editions)
            {
                parts.Add(ed.Title);
                parts.Add(ed.AppId);
                parts.Add(ed.BundleId);
                if (!string.IsNullOrEmpty(ed.BundleId) && !string.IsNullOrEmpty(ed.AppId))
                {
                    bundleMap.TryAdd(ed.BundleId, ed.AppId);
                }
            }
            idx[app.Id] = string.Join(' ', parts).ToLowerInvariant();
        }
        CatalogSearchIndex = idx;
        Volatile.Write(ref CatalogAppIdByBundleId, bundleMap);
    }

    internal void RebuildAvailabilityIndices()
    {
        var byBundle = new Dictionary<string, (string AppId, AvailabilityMeta Meta)>(AvailabilityByAppId.Count, StringComparer.OrdinalIgnoreCase);
        foreach (var (aid, meta) in AvailabilityByAppId)
        {
            if (string.IsNullOrEmpty(meta.BundleId)) continue;
            if (byBundle.TryGetValue(meta.BundleId, out var existing))
            {
                if ((!existing.Meta.IsAvailable && meta.IsAvailable) ||
                    CatalogParser.IsNewerVersion(meta.Version, existing.Meta.Version))
                {
                    byBundle[meta.BundleId] = (aid, meta);
                }
            }
            else
            {
                byBundle[meta.BundleId] = (aid, meta);
            }
        }
        Volatile.Write(ref AvailabilityByBundleId, byBundle);
        InvalidateDeviceUpdatesIndex();
    }

    internal byte[]? LoadBundledFile(string filename)
    {
        var baseDir = Platform.GetAppBaseDirectory();
        string[] candidates =
        [
            Path.Combine(baseDir, "Resources", "Catalog", filename),
            Path.Combine(baseDir, "Catalog", filename),
            Path.Combine(baseDir, filename)
        ];

        foreach (var path in candidates)
        {
            try
            {
                if (File.Exists(path))
                {
                    var fi = new FileInfo(path);
                    if (fi.Length is > 0 and <= MaxCatalogMirrorBytes)
                        return File.ReadAllBytes(path);
                }
            }
            catch { }
        }
        return null;
    }

    internal List<CatalogApp> LoadBundledCatalog()
    {
        var built = CatalogParser.BuildAppsFromSources(
            LoadBundledFile("catalog.txt"),
            LoadBundledFile("AppsList.txt"),
            LoadBundledFile("availability.json"));

        if (built.Availability.Count > 0)
        {
            AvailabilityByAppId = built.Availability;
            RebuildAvailabilityIndices();
        }
        return built.Apps;
    }

    public void ResetCatalogToDefaults()
    {
        var bundled = LoadBundledCatalog();
        var next = bundled.Count > 0 ? bundled : DefaultRuCatalog;
        Catalog.Clear();
        foreach (var a in next) Catalog.Add(a);
        SaveCatalog();
        StatusText = $"Каталог восстановлен ({Catalog.Count} прил.)";
    }

    public bool IsAppOwnedInLibrary(CatalogApp app, Guid? accountId)
    {
        if (!accountId.HasValue) return false;
        return app.Editions.Any(ed => GetOwnershipState(accountId, ed) == OwnershipCheckState.Owned);
    }

    public List<CatalogApp> FilteredAndSortedCatalog(Guid? accountId)
    {
        if (accountId == ActiveAccountId)
        {
            if (CachedDisplayedCatalog is not null)
                return CachedDisplayedCatalog;
            var computed = ComputeFilteredAndSortedCatalog(accountId);
            CachedDisplayedCatalog = computed;
            return computed;
        }
        return ComputeFilteredAndSortedCatalog(accountId);
    }

    private List<CatalogApp> ComputeFilteredAndSortedCatalog(Guid? accountId)
    {
        var q = StoreSearchQuery.Trim().ToLowerInvariant();
        IReadOnlySet<string>? fastOwnedSet = (StoreFilter == StoreFilterOption.OwnedInLibrary && accountId == ActiveAccountId)
            ? OwnedCatalogAppIds
            : null;

        var filtered = Catalog.Where(app =>
        {
            if (SelectedStoreCategory != "Все" && app.Category != SelectedStoreCategory) return false;

            switch (StoreFilter)
            {
                case StoreFilterOption.InAppStore:
                    if (!app.HasAvailableEdition) return false;
                    break;
                case StoreFilterOption.OwnedInLibrary:
                    if (fastOwnedSet is not null)
                    {
                        if (!fastOwnedSet.Contains(app.Id)) return false;
                    }
                    else
                    {
                        var effAccId = app.PreferredAccountId ?? accountId;
                        if (!IsAppOwnedInLibrary(app, effAccId)) return false;
                    }
                    break;
            }

            if (string.IsNullOrEmpty(q)) return true;
            if (CatalogSearchIndex.TryGetValue(app.Id, out var blob))
                return blob.Contains(q, StringComparison.Ordinal);
            return app.Name.Contains(q, StringComparison.OrdinalIgnoreCase);
        }).ToList();

        return StoreSort switch
        {
            StoreSortOption.DefaultOrder => filtered,
            StoreSortOption.NameAsc => filtered
                .OrderBy(a => a.Name, StringComparer.CurrentCultureIgnoreCase)
                .ToList(),
            StoreSortOption.AvailableFirst => filtered
                .OrderByDescending(a => a.HasAvailableEdition)
                .ThenBy(a => a.Name, StringComparer.CurrentCultureIgnoreCase)
                .ToList(),
            StoreSortOption.NewestFirst => SortCatalogNewestFirst(filtered),
            _ => filtered
        };
    }

    private static List<CatalogApp> SortCatalogNewestFirst(List<CatalogApp> source)
    {
        if (source.Count <= 1) return source;
        var keyed = new (CatalogApp App, string LatestDate, long MaxAppId)[source.Count];
        for (int i = 0; i < source.Count; i++)
        {
            var app = source[i];
            long maxId = 0;
            foreach (var ed in app.Editions)
            {
                if (long.TryParse(ed.AppId, out var id) && id > maxId)
                    maxId = id;
            }
            keyed[i] = (app, app.LatestAddedDate, maxId);
        }

        Array.Sort(keyed, static (a, b) =>
        {
            int dateCmp = string.CompareOrdinal(b.LatestDate, a.LatestDate);
            if (dateCmp != 0) return dateCmp;
            int idCmp = b.MaxAppId.CompareTo(a.MaxAppId);
            if (idCmp != 0) return idCmp;
            return string.Compare(a.App.Name, b.App.Name, StringComparison.CurrentCultureIgnoreCase);
        });

        var result = new List<CatalogApp>(keyed.Length);
        for (int i = 0; i < keyed.Length; i++) result.Add(keyed[i].App);
        return result;
    }

    public DeviceAppUpdateInfo? AvailableUpdate(DeviceInstalledApp deviceApp)
    {
        if (string.IsNullOrEmpty(deviceApp.Version)) return null;

        if (CachedDeviceUpdatesByBundleId is null)
        {
            var map = new Dictionary<string, DeviceAppUpdateInfo>(StringComparer.OrdinalIgnoreCase);
            foreach (var app in DeviceApps)
            {
                var info = ComputeSingleDeviceUpdate(app);
                if (info is not null && !string.IsNullOrEmpty(app.BundleId))
                {
                    map[app.BundleId] = info;
                }
            }
            CachedDeviceUpdatesByBundleId = map;
        }

        if (!string.IsNullOrEmpty(deviceApp.BundleId) &&
            CachedDeviceUpdatesByBundleId.TryGetValue(deviceApp.BundleId, out var cached))
        {
            return cached;
        }

        return ComputeSingleDeviceUpdate(deviceApp);
    }

    private DeviceAppUpdateInfo? ComputeSingleDeviceUpdate(DeviceInstalledApp deviceApp)
    {
        if (string.IsNullOrEmpty(deviceApp.Version)) return null;
        if (!string.IsNullOrEmpty(deviceApp.AppId) &&
            AvailabilityByAppId.TryGetValue(deviceApp.AppId, out var meta) &&
            !string.IsNullOrEmpty(meta.Version) &&
            CatalogParser.IsNewerVersion(meta.Version, deviceApp.Version))
        {
            return new DeviceAppUpdateInfo(meta.Version, deviceApp.AppId);
        }

        if (AvailabilityByBundleId.TryGetValue(deviceApp.BundleId, out var entry) &&
            !string.IsNullOrEmpty(entry.Meta.Version) &&
            CatalogParser.IsNewerVersion(entry.Meta.Version, deviceApp.Version))
        {
            return new DeviceAppUpdateInfo(entry.Meta.Version, entry.AppId);
        }

        return null;
    }

    internal string FindCatalogAppId(string bundleId)
    {
        if (string.IsNullOrEmpty(bundleId)) return "";
        var availMap = Volatile.Read(ref AvailabilityByBundleId);
        if (availMap.TryGetValue(bundleId, out var entry))
            return entry.AppId;
        var catalogMap = Volatile.Read(ref CatalogAppIdByBundleId);
        if (catalogMap.TryGetValue(bundleId, out var catalogId))
            return catalogId;
        return "";
    }

    private async Task<byte[]?> FetchUrlDataWithMirrorsAsync(string[] urlStrings, string label)
    {
        var ua = $"KOFFi/{AppVersion} (Windows)";
        foreach (var urlString in urlStrings)
        {
            if (!Uri.TryCreate(urlString, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps)
                continue;

            try
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, uri);
                req.Headers.TryAddWithoutValidation("User-Agent", ua);
                using var resp = await CatalogHttp.SendAsync(req, HttpCompletionOption.ResponseHeadersRead).ConfigureAwait(false);
                if (resp.IsSuccessStatusCode)
                {
                    var bytes = await HttpDownloadLimiter.ReadLimitedBytesAsync(resp.Content, MaxCatalogMirrorBytes).ConfigureAwait(false);
                    if (bytes is { Length: > 0 }) return bytes;
                }
                else
                {
                    Log($"Сеть [{label}] {uri.Host}: HTTP {(int)resp.StatusCode}");
                }
            }
            catch (Exception ex)
            {
                Log($"Сеть [{label}] {uri.Host}: {ex.Message}");
            }
        }
        return null;
    }

    public async Task SyncAllCatalogsAsync(bool silent = false)
    {
        if (Interlocked.CompareExchange(ref IsSyncingCatalogFlag, 1, 0) != 0) return;
        await Platform.InvokeOnUIAsync(() =>
        {
            IsSyncingCatalog = true;
            if (!silent) StatusText = "Обновляем базу приложений...";
        }).ConfigureAwait(false);

        try
        {
            var t1 = FetchUrlDataWithMirrorsAsync(OpenCatalogUrls, "catalog.txt");
            var t2 = FetchUrlDataWithMirrorsAsync(OpenAppsListUrls, "AppsList.txt");
            var t3 = FetchUrlDataWithMirrorsAsync(OpenAvailabilityUrls, "availability.json");
            await Task.WhenAll(t1, t2, t3).ConfigureAwait(false);

            var freshAvail = t3.Result;
            var effectiveAvail = freshAvail ?? LoadBundledFile("availability.json");

            // Parse heavy catalog + availability JSON completely off the UI thread
            var (built, bundledFallback) = await Task.Run(() =>
            {
                var parsed = CatalogParser.BuildAppsFromSources(t1.Result, t2.Result, effectiveAvail);
                if (freshAvail is { Length: > 0 } && parsed.Availability.Count > 0)
                {
                    var cachePath = Path.Combine(SupportDir, "availability_cache.json");
                    var tmp = cachePath + ".tmp";
                    try
                    {
                        File.WriteAllBytes(tmp, freshAvail);
                        AtomicFileOperations.MoveWithRetry(tmp, cachePath);
                    }
                    catch
                    {
                        try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
                    }
                }

                List<CatalogApp>? offline = null;
                if (parsed.Apps.Count == 0)
                {
                    offline = CatalogParser.BuildAppsFromSources(
                        LoadBundledFile("catalog.txt"),
                        LoadBundledFile("AppsList.txt"),
                        LoadBundledFile("availability.json")).Apps;
                }
                return (parsed, offline);
            }).ConfigureAwait(false);

            var loadedApps = built.Apps;
            bool usedOfflineBundle = false;

            if (loadedApps.Count == 0)
            {
                if (bundledFallback is { Count: > 0 })
                {
                    loadedApps = bundledFallback;
                    usedOfflineBundle = true;
                }
                else
                {
                    if (!silent)
                    {
                        Platform.InvokeOnUI(() => StatusText = "Не удалось загрузить базу — проверьте интернет (см. журнал)");
                    }
                    return;
                }
            }

            Platform.InvokeOnUI(() =>
            {
                if (built.Availability.Count > 0)
                {
                    AvailabilityByAppId = built.Availability;
                    RebuildAvailabilityIndices();
                }

                var localPrefs = Catalog
                    .Where(a => a.PreferredAccountId.HasValue)
                    .GroupBy(a => a.Id)
                    .ToDictionary(g => g.Key, g => g.First().PreferredAccountId!.Value, StringComparer.Ordinal);
                var localCustom = Catalog.Where(a => a.Category == "Свои").ToList();

                var merged = new List<CatalogApp>(loadedApps);
                foreach (var userApp in localCustom)
                {
                    if (!merged.Any(a => a.Id == userApp.Id))
                        merged.Insert(0, userApp);
                }

                foreach (var app in merged)
                {
                    if (!app.PreferredAccountId.HasValue && localPrefs.TryGetValue(app.Id, out var pref))
                        app.PreferredAccountId = pref;
                }

                Catalog.Clear();
                foreach (var app in merged) Catalog.Add(app);

                if (!usedOfflineBundle) LastCatalogSync = DateTimeOffset.UtcNow;
                SaveCatalog();
                SaveSettings();
                Icons.ResetFailedLookups();

                var liveCount = merged.Count(a => a.HasAvailableEdition);
                if (!silent)
                {
                    if (usedOfflineBundle)
                    {
                        StatusText = $"Офлайн-база: {merged.Count} прил. (нет связи с сервером)";
                    }
                    else
                    {
                        StatusText = liveCount > 0
                            ? $"База обновлена: {merged.Count} прил. ({liveCount} в App Store)"
                            : $"База обновлена: {merged.Count} прил.";
                    }
                }
            });
        }
        finally
        {
            Volatile.Write(ref IsSyncingCatalogFlag, 0);
            Platform.InvokeOnUI(() => IsSyncingCatalog = false);
        }
    }

    public async Task SearchAppStoreAsync(string query)
    {
        var myGen = ++SearchGeneration;
        var trimmed = query.Trim();
        if (trimmed.Length < 2)
        {
            Platform.InvokeOnUI(() =>
            {
                SearchResults.Clear();
                IsSearchingStore = false;
            });
            return;
        }

        var region = ActiveAccount?.Region.ToLowerInvariant() ?? "ru";
        var country = region.Length == 2 ? region : "ru";
        var url = $"https://itunes.apple.com/search?term={Uri.EscapeDataString(trimmed)}&country={country}&entity=software&limit=12";

        Platform.InvokeOnUI(() => IsSearchingStore = true);
        try
        {
            var data = await HttpDownloadLimiter.FetchHttpsBytesAsync(CatalogHttp, url, MaxStoreSearchBytes).ConfigureAwait(false);
            if (SearchGeneration != myGen || data is null) return;

            var parsed = await Task.Run(() =>
            {
                var list = new List<AppStoreSearchResult>();
                using var doc = JsonDocument.Parse(data);
                if (doc.RootElement.TryGetProperty("results", out var results) && results.ValueKind == JsonValueKind.Array)
                {
                    foreach (var item in results.EnumerateArray())
                    {
                        if (!item.TryGetProperty("trackId", out var tidProp) || !tidProp.TryGetInt64(out var tid)) continue;
                        if (!item.TryGetProperty("trackName", out var nameProp) || nameProp.GetString() is not { Length: > 0 } name) continue;

                        var bundle = item.TryGetProperty("bundleId", out var bp) ? bp.GetString() ?? "" : "";
                        var dev = item.TryGetProperty("sellerName", out var dp) ? dp.GetString() ?? "" : "";
                        var ver = item.TryGetProperty("version", out var vp) ? vp.GetString() ?? "" : "";
                        var genre = item.TryGetProperty("primaryGenreName", out var gp) ? gp.GetString() ?? "Приложение" : "Приложение";
                        var art = item.TryGetProperty("artworkUrl100", out var a100) ? a100.GetString() :
                                  (item.TryGetProperty("artworkUrl60", out var a60) ? a60.GetString() : null);

                        list.Add(new AppStoreSearchResult
                        {
                            Id = tid.ToString(),
                            Name = name,
                            BundleId = bundle,
                            Developer = dev,
                            Version = ver,
                            Genre = genre,
                            ArtworkUrl = CatalogParser.NormalizeHttpsUrl(art)
                        });
                    }
                }
                return list;
            }).ConfigureAwait(false);

            if (SearchGeneration == myGen)
            {
                Platform.InvokeOnUI(() =>
                {
                    SearchResults.Clear();
                    foreach (var r in parsed) SearchResults.Add(r);
                });
            }
        }
        catch (Exception ex)
        {
            if (SearchGeneration == myGen)
            {
                Log($"Ошибка поиска App Store: {ex.Message}");
            }
        }
        finally
        {
            if (SearchGeneration == myGen)
            {
                Platform.InvokeOnUI(() => IsSearchingStore = false);
            }
        }
    }
}
