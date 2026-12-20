using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using KOFFi.Core.Models;

namespace KOFFi.Core.Services;

/// <summary>
/// Disk-cached, batched icon service for Store, Local IPA Library, My iPhone, and Account Library.
/// Resolves artwork via direct URL -> iTunes Lookup (RU/US/KZ) -> IPA embedded icon -> Russian brand favicons.
/// </summary>
public sealed class IconService
{
    private static readonly HttpClient Http = CreateHttpClient();
    private readonly string _cacheDir;
    private readonly IPlatformServices _platform;
    private readonly object _lock = new();

    private const int MaxIconResponseBytes = 10 * 1024 * 1024; // 10 MB safety cap

    private readonly HashSet<string> _inFlight = new(StringComparer.Ordinal);
    private readonly HashSet<string> _attemptedKeys = new(StringComparer.Ordinal);
    private readonly Dictionary<string, CatalogApp> _pendingApps = new(StringComparer.Ordinal);
    private readonly Queue<string> _pendingOrder = new();
    private bool _isProcessingQueue;

    private readonly Dictionary<string, IdentifierRequest> _pendingIds = new(StringComparer.Ordinal);
    private readonly Queue<string> _pendingIdOrder = new();
    private bool _isProcessingIdQueue;

    private HashSet<string>? _diskCacheFileNames;

    public int CacheGeneration { get; private set; }

    public event Action<string, string>? IconReady;
    public event Action? CacheCleared;

    private sealed record IdentifierRequest(string CacheKey, string AppId, string BundleId, string Name, string? IconUrl);

    public IconService(IPlatformServices platform)
    {
        _platform = platform;
        _cacheDir = Path.Combine(platform.GetAppDataDirectory(), "IconCacheV2");
        Directory.CreateDirectory(_cacheDir);
        _ = Task.Run(EnsureDiskIndexLoaded);
    }

    private HashSet<string> EnsureDiskIndexLoaded()
    {
        lock (_lock)
        {
            if (_diskCacheFileNames is not null) return _diskCacheFileNames;
        }

        var loaded = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            if (Directory.Exists(_cacheDir))
            {
                foreach (var f in Directory.EnumerateFiles(_cacheDir, "*.png", SearchOption.TopDirectoryOnly))
                {
                    var name = Path.GetFileName(f);
                    if (!string.IsNullOrEmpty(name)) loaded.Add(name);
                }
            }
        }
        catch { }

        lock (_lock)
        {
            if (_diskCacheFileNames is null)
            {
                _diskCacheFileNames = loaded;
            }
            return _diskCacheFileNames;
        }
    }

    private static HttpClient CreateHttpClient()
    {
        var client = new HttpClient { Timeout = TimeSpan.FromSeconds(10) };
        client.DefaultRequestHeaders.TryAddWithoutValidation("User-Agent",
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36");
        return client;
    }

    public static string GetHashedFileName(string key)
    {
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(key));
        return Convert.ToHexString(hash).ToLowerInvariant() + ".png";
    }

    public string GetCacheFilePath(string key) => Path.Combine(_cacheDir, GetHashedFileName(key));

    /// <summary>
    /// O(1) in-memory disk index lookup — performs zero File.Exists / stat() syscalls on the UI thread during scroll.
    /// </summary>
    public string? TryGetCachedPath(string key)
    {
        var fileName = GetHashedFileName(key);
        var idx = EnsureDiskIndexLoaded();
        lock (_lock)
        {
            if (!idx.Contains(fileName)) return null;
        }
        return Path.Combine(_cacheDir, fileName);
    }

    public void InvalidateCachedEntry(string filePath)
    {
        var name = Path.GetFileName(filePath);
        if (string.IsNullOrEmpty(name)) return;
        lock (_lock)
        {
            _diskCacheFileNames?.Remove(name);
        }
    }

    public void ResetFailedLookups()
    {
        lock (_lock)
        {
            _attemptedKeys.Clear();
            CacheGeneration++;
        }
    }

    public void ClearCache()
    {
        lock (_lock)
        {
            _pendingApps.Clear();
            _pendingOrder.Clear();
            _pendingIds.Clear();
            _pendingIdOrder.Clear();
            _attemptedKeys.Clear();
            _inFlight.Clear();
            _diskCacheFileNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            CacheGeneration++;
        }

        var dir = _cacheDir;
        Task.Run(() =>
        {
            try
            {
                if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true);
                Directory.CreateDirectory(dir);
            }
            catch { }
        });

        _platform.InvokeOnUI(() => CacheCleared?.Invoke());
    }

    public void RequestForCatalogApp(CatalogApp app)
    {
        var existing = TryGetCachedPath(app.Id);
        if (existing is not null)
        {
            NotifyReady(app.Id, existing);
            return;
        }

        bool startWorker = false;
        lock (_lock)
        {
            if (_inFlight.Contains(app.Id) || _attemptedKeys.Contains(app.Id) || _pendingApps.ContainsKey(app.Id))
                return;
            _pendingApps[app.Id] = app;
            _pendingOrder.Enqueue(app.Id);
            if (!_isProcessingQueue)
            {
                _isProcessingQueue = true;
                startWorker = true;
            }
        }

        if (startWorker)
        {
            _ = Task.Run(ProcessCatalogQueueAsync);
        }
    }

    public void RequestForLocalIpa(LocalIpaFile file)
    {
        var key = file.IconCacheKey;
        var existing = TryGetCachedPath(key);
        if (existing is not null)
        {
            NotifyReady(key, existing);
            return;
        }

        int gen;
        lock (_lock)
        {
            if (_inFlight.Contains(key) || _attemptedKeys.Contains(key)) return;
            _inFlight.Add(key);
            gen = CacheGeneration;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                await ExtractAndCacheIconFromIpaAsync(file.Path, key).ConfigureAwait(false);
            }
            finally
            {
                lock (_lock)
                {
                    if (CacheGeneration == gen)
                    {
                        _inFlight.Remove(key);
                        _attemptedKeys.Add(key);
                    }
                }
            }
        });
    }

    public void RequestForIdentifier(string cacheKey, string appId, string bundleId, string name, string? iconUrl = null)
    {
        var existing = TryGetCachedPath(cacheKey);
        if (existing is not null)
        {
            NotifyReady(cacheKey, existing);
            return;
        }

        bool startWorker = false;
        lock (_lock)
        {
            if (_inFlight.Contains(cacheKey) || _attemptedKeys.Contains(cacheKey) || _pendingIds.ContainsKey(cacheKey))
                return;
            _pendingIds[cacheKey] = new IdentifierRequest(cacheKey, appId, bundleId, name, iconUrl);
            _pendingIdOrder.Enqueue(cacheKey);
            if (!_isProcessingIdQueue)
            {
                _isProcessingIdQueue = true;
                startWorker = true;
            }
        }

        if (startWorker)
        {
            _ = Task.Run(ProcessIdentifierQueueAsync);
        }
    }

    public async Task ExtractAndCacheIconFromIpaAsync(string ipaPath, string cacheKey)
    {
        var (iconUrl, embeddedBytes) = await Task.Run(() => IpaInspector.ExtractIconSourceFromIpa(ipaPath)).ConfigureAwait(false);
        byte[]? data = embeddedBytes;

        if (data is null && !string.IsNullOrEmpty(iconUrl))
        {
            data = await FetchImageBytesAsync(iconUrl).ConfigureAwait(false);
        }

        if (data is { Length: > 250 })
        {
            var saved = WriteCacheFile(cacheKey, data);
            if (saved is not null) NotifyReady(cacheKey, saved);
        }
    }

    private async Task ProcessCatalogQueueAsync()
    {
        try
        {
            while (true)
            {
                await Task.Delay(90).ConfigureAwait(false);
                var batch = new List<CatalogApp>();
                int gen;

                lock (_lock)
                {
                    gen = CacheGeneration;
                    while (batch.Count < 16 && _pendingOrder.Count > 0)
                    {
                        var id = _pendingOrder.Dequeue();
                        if (_pendingApps.Remove(id, out var app))
                        {
                            batch.Add(app);
                            _inFlight.Add(app.Id);
                        }
                    }

                    if (batch.Count == 0)
                    {
                        _isProcessingQueue = false;
                        return;
                    }
                }

                await ProcessCatalogBatchAsync(batch, gen).ConfigureAwait(false);
            }
        }
        catch
        {
            lock (_lock) _isProcessingQueue = false;
        }
    }

    private async Task ProcessCatalogBatchAsync(List<CatalogApp> batch, int gen)
    {
        var directUrls = new Dictionary<string, string>(StringComparer.Ordinal);
        var appToCandidates = new Dictionary<string, List<string>>(StringComparer.Ordinal);
        var allTrackIds = new List<string>();
        var seenTrackIds = new HashSet<string>(StringComparer.Ordinal);

        foreach (var app in batch)
        {
            if (!string.IsNullOrEmpty(app.IconUrl))
            {
                directUrls[app.Id] = app.IconUrl;
            }
            else
            {
                var ids = CandidateAppIds(app);
                appToCandidates[app.Id] = ids;
                foreach (var tid in ids)
                {
                    if (seenTrackIds.Add(tid)) allTrackIds.Add(tid);
                }
            }
        }

        var artMap = new Dictionary<string, string>(StringComparer.Ordinal);
        var (ruMap, ruOk) = await BatchLookupArtworkAsync(allTrackIds, "ru").ConfigureAwait(false);
        foreach (var (k, v) in ruMap) artMap[k] = v;

        var unresolvedRu = batch
            .Where(a => !directUrls.ContainsKey(a.Id) && !(appToCandidates.GetValueOrDefault(a.Id) ?? []).Any(artMap.ContainsKey))
            .SelectMany(a => appToCandidates.GetValueOrDefault(a.Id) ?? [])
            .Distinct(StringComparer.Ordinal)
            .ToList();

        bool usOk = true;
        if (unresolvedRu.Count > 0)
        {
            var (usMap, ok) = await BatchLookupArtworkAsync(unresolvedRu, "us").ConfigureAwait(false);
            usOk = ok;
            foreach (var (k, v) in usMap) artMap[k] = v;
        }

        var unresolvedUs = batch
            .Where(a => !directUrls.ContainsKey(a.Id) && !(appToCandidates.GetValueOrDefault(a.Id) ?? []).Any(artMap.ContainsKey))
            .SelectMany(a => appToCandidates.GetValueOrDefault(a.Id) ?? [])
            .Distinct(StringComparer.Ordinal)
            .ToList();

        bool kzOk = true;
        if (unresolvedUs.Count > 0)
        {
            var (kzMap, ok) = await BatchLookupArtworkAsync(unresolvedUs, "kz").ConfigureAwait(false);
            kzOk = ok;
            foreach (var (k, v) in kzMap) artMap[k] = v;
        }

        bool lookupSucceeded = ruOk || usOk || kzOk;

        var jobs = new List<(string AppId, string[] Urls)>();
        foreach (var app in batch)
        {
            if (directUrls.TryGetValue(app.Id, out var direct))
            {
                jobs.Add((app.Id, [direct]));
                continue;
            }
            var matchedId = (appToCandidates.GetValueOrDefault(app.Id) ?? []).FirstOrDefault(artMap.ContainsKey);
            if (matchedId is not null && artMap.TryGetValue(matchedId, out var artUrl))
            {
                jobs.Add((app.Id, [artUrl]));
                continue;
            }
            var domain = OfficialBrandDomain(app.Name, app.SearchKeywords);
            if (domain is not null)
            {
                jobs.Add((app.Id, [
                    $"https://favicon.yandex.net/favicon/v2/https://{domain}?size=120&stub=0",
                    $"https://www.google.com/s2/favicons?domain={domain}&sz=128"
                ]));
            }
        }

        var resolvedIds = new ConcurrentBag<string>();
        await Parallel.ForEachAsync(jobs, new ParallelOptions { MaxDegreeOfParallelism = 6 }, async (job, _) =>
        {
            foreach (var url in job.Urls)
            {
                var bytes = await FetchImageBytesAsync(url).ConfigureAwait(false);
                if (bytes is { Length: > 250 })
                {
                    var saved = WriteCacheFile(job.AppId, bytes);
                    if (saved is not null)
                    {
                        resolvedIds.Add(job.AppId);
                        NotifyReady(job.AppId, saved);
                        return;
                    }
                }
            }
        }).ConfigureAwait(false);

        var resolvedSet = new HashSet<string>(resolvedIds, StringComparer.Ordinal);
        lock (_lock)
        {
            if (CacheGeneration != gen) return;
            foreach (var app in batch)
            {
                _inFlight.Remove(app.Id);
                if (resolvedSet.Contains(app.Id) || lookupSucceeded)
                {
                    _attemptedKeys.Add(app.Id);
                }
            }
        }
    }

    private async Task ProcessIdentifierQueueAsync()
    {
        try
        {
            while (true)
            {
                await Task.Delay(80).ConfigureAwait(false);
                var batch = new List<IdentifierRequest>();
                int gen;

                lock (_lock)
                {
                    gen = CacheGeneration;
                    while (batch.Count < 16 && _pendingIdOrder.Count > 0)
                    {
                        var key = _pendingIdOrder.Dequeue();
                        if (_pendingIds.Remove(key, out var req))
                        {
                            batch.Add(req);
                            _inFlight.Add(key);
                        }
                    }

                    if (batch.Count == 0)
                    {
                        _isProcessingIdQueue = false;
                        return;
                    }
                }

                await ProcessIdentifierBatchAsync(batch, gen).ConfigureAwait(false);
            }
        }
        catch
        {
            lock (_lock) _isProcessingIdQueue = false;
        }
    }

    private async Task ProcessIdentifierBatchAsync(List<IdentifierRequest> batch, int gen)
    {
        var appIds = batch
            .Where(r => string.IsNullOrEmpty(r.IconUrl) && !string.IsNullOrEmpty(r.AppId) && r.AppId.All(char.IsAsciiDigit))
            .Select(r => r.AppId)
            .Distinct(StringComparer.Ordinal)
            .ToList();

        var artByAppId = new Dictionary<string, string>(StringComparer.Ordinal);
        if (appIds.Count > 0)
        {
            var (ru, _) = await BatchLookupArtworkAsync(appIds, "ru").ConfigureAwait(false);
            foreach (var (k, v) in ru) artByAppId[k] = v;
            var missingUs = appIds.Where(id => !artByAppId.ContainsKey(id)).ToList();
            if (missingUs.Count > 0)
            {
                var (us, _) = await BatchLookupArtworkAsync(missingUs, "us").ConfigureAwait(false);
                foreach (var (k, v) in us) artByAppId[k] = v;
            }
        }

        await Parallel.ForEachAsync(batch, new ParallelOptions { MaxDegreeOfParallelism = 4 }, async (req, _) =>
        {
            var direct = !string.IsNullOrEmpty(req.IconUrl)
                ? req.IconUrl
                : (!string.IsNullOrEmpty(req.AppId) && artByAppId.TryGetValue(req.AppId, out var u) ? u : null);

            if (!string.IsNullOrEmpty(direct))
            {
                var bytes = await FetchImageBytesAsync(direct).ConfigureAwait(false);
                if (bytes is { Length: > 250 })
                {
                    var saved = WriteCacheFile(req.CacheKey, bytes);
                    if (saved is not null) { NotifyReady(req.CacheKey, saved); return; }
                }
            }

            if (!string.IsNullOrEmpty(req.BundleId))
            {
                var enc = Uri.EscapeDataString(req.BundleId);
                foreach (var reg in new[] { "ru", "us" })
                {
                    try
                    {
                        var raw = await HttpDownloadLimiter.FetchHttpsBytesAsync(
                            Http,
                            $"https://itunes.apple.com/lookup?bundleId={enc}&country={reg}",
                            MaxIconResponseBytes).ConfigureAwait(false);
                        if (raw is null) continue;
                        using var doc = JsonDocument.Parse(raw);
                        if (doc.RootElement.TryGetProperty("results", out var results) &&
                            results.ValueKind == JsonValueKind.Array &&
                            results.GetArrayLength() > 0)
                        {
                            var first = results[0];
                            string? art = null;
                            if (first.TryGetProperty("artworkUrl512", out var a512)) art = a512.GetString();
                            else if (first.TryGetProperty("artworkUrl100", out var a100))
                                art = a100.GetString()?.Replace("100x100bb", "256x256bb", StringComparison.Ordinal);

                            if (!string.IsNullOrEmpty(art))
                            {
                                var bytes = await FetchImageBytesAsync(art).ConfigureAwait(false);
                                if (bytes is { Length: > 250 })
                                {
                                    var saved = WriteCacheFile(req.CacheKey, bytes);
                                    if (saved is not null) { NotifyReady(req.CacheKey, saved); return; }
                                }
                            }
                        }
                    }
                    catch { }
                }
            }

            var domain = OfficialBrandDomain(req.Name, req.BundleId);
            if (domain is not null)
            {
                foreach (var url in new[]
                {
                    $"https://favicon.yandex.net/favicon/v2/https://{domain}?size=120&stub=0",
                    $"https://www.google.com/s2/favicons?domain={domain}&sz=128"
                })
                {
                    var bytes = await FetchImageBytesAsync(url).ConfigureAwait(false);
                    if (bytes is { Length: > 250 })
                    {
                        var saved = WriteCacheFile(req.CacheKey, bytes);
                        if (saved is not null) { NotifyReady(req.CacheKey, saved); return; }
                    }
                }
            }
        }).ConfigureAwait(false);

        lock (_lock)
        {
            if (CacheGeneration != gen) return;
            foreach (var req in batch)
            {
                _inFlight.Remove(req.CacheKey);
                _attemptedKeys.Add(req.CacheKey);
            }
        }
    }

    private static List<string> CandidateAppIds(CatalogApp app)
    {
        var valid = app.Editions
            .Where(e => !string.IsNullOrEmpty(e.AppId) && e.AppId.All(char.IsAsciiDigit))
            .OrderByDescending(e => e.IsAvailableInStore)
            .ThenByDescending(e => long.TryParse(e.AppId, out var id) ? id : 0)
            .ToList();

        var result = valid.Select(e => e.AppId).Distinct(StringComparer.Ordinal).Take(3).ToList();
        var orig = valid.FirstOrDefault(e =>
        {
            var t = e.Title.ToLowerInvariant();
            return t.Contains("оригинал") || t.Contains("основная");
        });
        if (orig is not null && !result.Contains(orig.AppId))
        {
            result.Add(orig.AppId);
        }
        return result;
    }

    private static async Task<(Dictionary<string, string> Map, bool NetworkOk)> BatchLookupArtworkAsync(List<string> ids, string country)
    {
        var combined = new Dictionary<string, string>(StringComparer.Ordinal);
        if (ids.Count == 0) return (combined, true);
        bool anyOk = false;

        for (int start = 0; start < ids.Count; start += 35)
        {
            var chunk = ids.Skip(start).Take(35);
            var url = $"https://itunes.apple.com/lookup?id={string.Join(",", chunk)}&country={country}";
            try
            {
                var data = await HttpDownloadLimiter.FetchHttpsBytesAsync(Http, url, MaxIconResponseBytes).ConfigureAwait(false);
                if (data is null) continue;
                anyOk = true;
                using var doc = JsonDocument.Parse(data);
                if (doc.RootElement.TryGetProperty("results", out var results) && results.ValueKind == JsonValueKind.Array)
                {
                    foreach (var item in results.EnumerateArray())
                    {
                        if (!item.TryGetProperty("trackId", out var tidProp) || !tidProp.TryGetInt64(out var tid)) continue;
                        var idStr = tid.ToString();
                        if (item.TryGetProperty("artworkUrl512", out var a512) && a512.GetString() is { Length: > 0 } s512)
                        {
                            combined[idStr] = s512;
                        }
                        else if (item.TryGetProperty("artworkUrl100", out var a100) && a100.GetString() is { Length: > 0 } s100)
                        {
                            combined[idStr] = s100.Replace("100x100bb", "256x256bb", StringComparison.Ordinal);
                        }
                    }
                }
            }
            catch { }
        }

        return (combined, anyOk);
    }

    private static async Task<byte[]?> FetchImageBytesAsync(string urlString)
    {
        try
        {
            var data = await HttpDownloadLimiter.FetchHttpsBytesAsync(Http, urlString, MaxIconResponseBytes).ConfigureAwait(false);
            return data is { Length: > 250 } ? data : null;
        }
        catch
        {
            return null;
        }
    }

    private string? WriteCacheFile(string key, byte[] bytes)
    {
        var fileName = GetHashedFileName(key);
        var dest = Path.Combine(_cacheDir, fileName);
        var tmp = dest + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            Directory.CreateDirectory(_cacheDir);
            File.WriteAllBytes(tmp, bytes);
            AtomicFileOperations.MoveWithRetry(tmp, dest);

            var idx = EnsureDiskIndexLoaded();
            lock (_lock)
            {
                idx.Add(fileName);
            }
            return dest;
        }
        catch
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            return null;
        }
    }

    private void NotifyReady(string key, string path)
    {
        _platform.InvokeOnUI(() => IconReady?.Invoke(key, path));
    }

    private static readonly (string Match, string Domain)[] BrandDomainRules =
    [
        ("сбер", "sberbank.ru"),
        ("т-банк", "tbank.ru"),
        ("т-бизнес", "tbank.ru"),
        ("тинькофф", "tbank.ru"),
        ("альфа", "alfabank.ru"),
        ("втб", "vtb.ru"),
        ("газпромбанк", "gazprombank.ru"),
        ("совкомбанк", "sovcombank.ru"),
        ("халва", "halvacard.ru"),
        ("псб", "psbank.ru"),
        ("промсвязь", "psbank.ru"),
        ("россельхоз", "rshb.ru"),
        ("почта банк", "pochtabank.ru"),
        ("мкб", "mkb.ru"),
        ("уралсиб", "uralsib.ru"),
        ("открытие", "open.ru"),
        ("райффайзен", "raiffeisen.ru"),
        ("мтс банк", "mtsbank.ru"),
        ("дом.рф", "domrfbank.ru"),
        ("ак барс", "akbars.ru"),
        ("санкт-петербург", "bspb.ru"),
        ("русский стандарт", "rsb.ru"),
        ("зенит", "zenit.ru"),
        ("новиком", "novikom.ru"),
        ("бкс", "bcs.ru"),
        ("точка", "tochka.com"),
        ("модульбанк", "modulbank.ru"),
        ("убрир", "ubrr.ru"),
        ("локо-банк", "lockobank.ru"),
        ("ренессанс", "rencredit.ru"),
        ("авангард", "avangard.ru"),
        ("синара", "sinara.ru"),
        ("абсолют", "absolutbank.ru"),
        ("примсоц", "pskb.com"),
        ("кубань кредит", "kk.bank"),
        ("ббр", "bbr.ru"),
        ("бланк", "blanc.ru"),
        ("хлынов", "bank-hlynov.ru"),
        ("металлинвест", "metallinvestbank.ru"),
        ("аверс", "aversbank.ru"),
        ("датабанк", "databank.ru"),
        ("ozon банк", "finance.ozon.ru"),
        ("2гис", "2gis.ru"),
        ("аэрофлот", "aeroflot.ru"),
        ("s7", "s7.ru"),
        ("победа", "pobeda.aero"),
        ("юmoney", "yoomoney.ru"),
        ("вконтакте", "vk.com"),
        ("вк", "vk.com"),
        ("mail.ru", "mail.ru"),
        ("авито", "avito.ru"),
        ("госуслуги", "gosuslugi.ru"),
        ("самокат", "samokat.ru")
    ];

    public static string? OfficialBrandDomain(string name, string keywords)
    {
        var haystack = (name + " " + keywords).ToLowerInvariant();
        foreach (var (match, domain) in BrandDomainRules)
        {
            if (ContainsBrandToken(haystack, match))
                return domain;
        }
        return null;
    }

    private static bool ContainsBrandToken(string haystack, string token)
    {
        // Short tokens (<= 3 chars like "s7", "вк", "втб", "бкс") require strict non-alphanumeric word boundaries
        // so "s7" matches "S7 Airlines" / "s7.ru" without false-matching "iOS7" or "com.demo.pass7".
        bool strictEnd = token.Length <= 3;
        int searchFrom = 0;
        while (searchFrom <= haystack.Length - token.Length)
        {
            int idx = haystack.IndexOf(token, searchFrom, StringComparison.Ordinal);
            if (idx < 0) return false;

            bool startBoundary = idx == 0 || !char.IsLetterOrDigit(haystack[idx - 1]);
            int afterIdx = idx + token.Length;
            bool endBoundary = !strictEnd || afterIdx >= haystack.Length || !char.IsLetterOrDigit(haystack[afterIdx]);

            if (startBoundary && endBoundary)
                return true;

            searchFrom = idx + 1;
        }
        return false;
    }
}
