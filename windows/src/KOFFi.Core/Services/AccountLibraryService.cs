using System.Text.Json;
using KOFFi.Core.Models;

namespace KOFFi.Core.Services;

public sealed class AccountLibraryService
{
    public static AccountLibraryService Shared { get; } = new();

    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(12) };
    private readonly object _cacheLock = new();
    private readonly Dictionary<string, (string Name, string Bundle, string Art)> _lookupCache = new(StringComparer.Ordinal);

    private static readonly string[] NonAppBoolFlags = ["isInApp", "inApp", "isSubscription", "subscription", "isConsumable"];
    private static readonly string[] TypeKeys = ["itemType", "kind", "mediaType", "productType", "entityType", "pliType", "contentType", "type", "lineItemType"];
    private static readonly string[] NonAppTypeSubstrings =
    [
        "inapp", "in-app", "in_app", "iap", "subscription", "song",
        "music", "album", "movie", "tvshow", "episode", "ebook",
        "book", "podcast", "audiobook", "tone", "icloud", "storage",
        "gift", "donation"
    ];

    private sealed class RawPurchase
    {
        public string AdamId { get; set; } = "";
        public string Title { get; set; } = "";
        public string BundleId { get; set; } = "";
        public string PurchaseDate { get; set; } = "";
        public string? IconUrl { get; set; }
    }

    private static bool IsNonAppObject(JsonElement obj)
    {
        foreach (var flag in NonAppBoolFlags)
        {
            if (obj.TryGetProperty(flag, out var prop) && prop.ValueKind == JsonValueKind.True)
                return true;
        }

        foreach (var key in TypeKeys)
        {
            if (!obj.TryGetProperty(key, out var prop) || prop.ValueKind != JsonValueKind.String) continue;
            var low = (prop.GetString() ?? "").ToLowerInvariant();
            if (NonAppTypeSubstrings.Any(s => low.Contains(s, StringComparison.Ordinal)))
                return true;
        }

        return false;
    }

    private static string StringVal(JsonElement obj, params string[] keys)
    {
        foreach (var k in keys)
        {
            if (!obj.TryGetProperty(k, out var prop)) continue;
            if (prop.ValueKind == JsonValueKind.String)
            {
                var s = prop.GetString();
                if (!string.IsNullOrEmpty(s)) return s;
            }
            else if (prop.ValueKind == JsonValueKind.Number && prop.TryGetInt64(out var n))
            {
                return n.ToString();
            }
        }
        return "";
    }

    private static List<RawPurchase> ParsePurchases(JsonElement root)
    {
        var found = new Dictionary<string, RawPurchase>(StringComparer.Ordinal);

        void Walk(JsonElement el, string inheritedDate, int depth)
        {
            if (depth >= 32) return;
            if (el.ValueKind == JsonValueKind.Object)
            {
                if (IsNonAppObject(el)) return;

                var localDate = StringVal(el, "purchaseDate", "formattedPurchaseDate", "purchaseDateFormatted", "invoiceDate", "date", "createdDate");
                var effectiveDate = !string.IsNullOrEmpty(localDate) ? localDate : inheritedDate;

                var adamId = StringVal(el, "adamId", "salableAdamId", "sadamId", "itemId", "trackId", "appId", "contentId", "productId");
                if (adamId.Length is >= 6 and <= 12 && adamId.All(char.IsAsciiDigit))
                {
                    var title = StringVal(el, "localizedTitle", "title", "localizedContentName", "itemName", "trackName", "appName", "displayName", "name");
                    var bundle = StringVal(el, "bundleId", "bundleIdentifier", "softwareVersionBundleId");
                    var art = StringVal(el, "artworkUrl512", "artworkUrl100", "artworkUrl", "iconUrl", "imageUrl", "coverArtUrl");
                    if (string.IsNullOrEmpty(art) && el.TryGetProperty("artwork", out var aw) && aw.ValueKind == JsonValueKind.Object)
                    {
                        art = StringVal(aw, "url");
                    }
                    if (art.StartsWith("//", StringComparison.Ordinal)) art = "https:" + art;
                    if (art.StartsWith("http://", StringComparison.OrdinalIgnoreCase)) art = "https://" + art["http://".Length..];
                    if (art.Contains("{w}", StringComparison.Ordinal))
                    {
                        art = art.Replace("{w}", "256").Replace("{h}", "256").Replace("{f}", "png");
                    }
                    var safeArt = CatalogParser.NormalizeHttpsUrl(art);

                    found.TryGetValue(adamId, out var existing);
                    found[adamId] = new RawPurchase
                    {
                        AdamId = adamId,
                        Title = !string.IsNullOrEmpty(title) ? title : (existing?.Title ?? ""),
                        BundleId = !string.IsNullOrEmpty(bundle) ? bundle : (existing?.BundleId ?? ""),
                        PurchaseDate = !string.IsNullOrEmpty(effectiveDate) ? effectiveDate : (existing?.PurchaseDate ?? ""),
                        IconUrl = !string.IsNullOrEmpty(safeArt) ? safeArt : existing?.IconUrl
                    };
                }

                foreach (var prop in el.EnumerateObject())
                {
                    if (prop.Value.ValueKind is JsonValueKind.Object or JsonValueKind.Array)
                    {
                        Walk(prop.Value, effectiveDate, depth + 1);
                    }
                }
            }
            else if (el.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in el.EnumerateArray())
                {
                    Walk(item, inheritedDate, depth + 1);
                }
            }
        }

        Walk(root, "", 0);
        return found.Values.ToList();
    }

    private async Task EnrichWithItunesLookupAsync(List<RawPurchase> items, string country)
    {
        var missingIds = items
            .Where(i => string.IsNullOrEmpty(i.Title) || string.IsNullOrEmpty(i.BundleId) || string.IsNullOrEmpty(i.IconUrl))
            .Select(i => i.AdamId)
            .Distinct(StringComparer.Ordinal)
            .ToList();
        if (missingIds.Count == 0) return;

        var lookupMap = new Dictionary<string, (string Name, string Bundle, string Art)>(StringComparer.Ordinal);
        lock (_cacheLock)
        {
            foreach (var id in missingIds)
            {
                if (_lookupCache.TryGetValue(id, out var cached))
                    lookupMap[id] = cached;
            }
        }

        var uncachedIds = missingIds.Where(id => !lookupMap.ContainsKey(id)).ToList();
        var cleanCountry = (country ?? "").Trim().ToLowerInvariant();
        if (cleanCountry.Length != 2 || !cleanCountry.All(char.IsAsciiLetter)) cleanCountry = "ru";
        var regions = cleanCountry == "us" ? new[] { "us" } : new[] { cleanCountry, "us" };

        for (int start = 0; start < uncachedIds.Count; start += 50)
        {
            var chunk = uncachedIds.Skip(start).Take(50).ToList();
            foreach (var reg in regions)
            {
                var pending = chunk.Where(id => !lookupMap.ContainsKey(id)).ToList();
                if (pending.Count == 0) break;

                try
                {
                    var url = $"https://itunes.apple.com/lookup?id={string.Join(",", pending)}&country={reg}";
                    var bytes = await HttpDownloadLimiter.FetchHttpsBytesAsync(Http, url, maxBytes: 10 * 1024 * 1024).ConfigureAwait(false);
                    if (bytes is null) continue;
                    using var doc = JsonDocument.Parse(bytes);
                    if (!doc.RootElement.TryGetProperty("results", out var results) || results.ValueKind != JsonValueKind.Array)
                        continue;

                    foreach (var r in results.EnumerateArray())
                    {
                        if (!r.TryGetProperty("trackId", out var tidProp) || !tidProp.TryGetInt64(out var tid)) continue;
                        var idStr = tid.ToString();
                        var name = StringVal(r, "trackName");
                        var bundle = StringVal(r, "bundleId");
                        var art = StringVal(r, "artworkUrl512");
                        if (string.IsNullOrEmpty(art))
                        {
                            var art100 = StringVal(r, "artworkUrl100");
                            art = art100.Replace("100x100bb", "256x256bb", StringComparison.Ordinal);
                        }
                        lookupMap[idStr] = (name, bundle, art);
                    }
                }
                catch
                {
                    // Ignore transient iTunes lookup errors
                }
            }
        }

        if (uncachedIds.Count > 0)
        {
            lock (_cacheLock)
            {
                foreach (var id in uncachedIds)
                {
                    if (lookupMap.TryGetValue(id, out var meta))
                        _lookupCache[id] = meta;
                }
            }
        }

        foreach (var item in items)
        {
            if (lookupMap.TryGetValue(item.AdamId, out var meta))
            {
                if (string.IsNullOrEmpty(item.Title) && !string.IsNullOrEmpty(meta.Name)) item.Title = meta.Name;
                if (string.IsNullOrEmpty(item.BundleId) && !string.IsNullOrEmpty(meta.Bundle)) item.BundleId = meta.Bundle;
                if (string.IsNullOrEmpty(item.IconUrl) && !string.IsNullOrEmpty(meta.Art)) item.IconUrl = meta.Art;
            }
        }
    }

    public async Task<List<AccountLibraryItem>> ExtractPurchasesFromCapturedJsonAsync(
        string rawText,
        AppleAccountProfile account,
        IReadOnlyList<CatalogApp> catalog)
    {
        List<RawPurchase> rawList;
        try
        {
            using var doc = JsonDocument.Parse(rawText);
            rawList = ParsePurchases(doc.RootElement);
        }
        catch
        {
            return [];
        }

        if (rawList.Count == 0) return [];

        var catalogByAppId = new Dictionary<string, (CatalogApp App, AppEdition Edition)>(StringComparer.Ordinal);
        foreach (var app in catalog)
        {
            foreach (var ed in app.Editions)
            {
                if (!string.IsNullOrEmpty(ed.AppId))
                    catalogByAppId[ed.AppId] = (app, ed);
            }
        }

        // Pre-fill known catalog metadata before hitting iTunes Lookup HTTP API (instant 0ms resolution for removed RU apps)
        foreach (var r in rawList)
        {
            if (catalogByAppId.TryGetValue(r.AdamId, out var known))
            {
                if (string.IsNullOrEmpty(r.Title) && !string.IsNullOrEmpty(known.App.Name))
                    r.Title = known.App.Name;
                if (string.IsNullOrEmpty(r.BundleId) && !string.IsNullOrEmpty(known.Edition.BundleId))
                    r.BundleId = known.Edition.BundleId;
                if (string.IsNullOrEmpty(r.IconUrl) && !string.IsNullOrEmpty(known.App.IconUrl))
                    r.IconUrl = known.App.IconUrl;
            }
        }

        await EnrichWithItunesLookupAsync(rawList, account.Region).ConfigureAwait(false);

        var output = new List<AccountLibraryItem>();
        foreach (var r in rawList)
        {
            if (catalogByAppId.TryGetValue(r.AdamId, out var match))
            {
                output.Add(new AccountLibraryItem
                {
                    Name = !string.IsNullOrEmpty(r.Title) ? r.Title : match.App.Name,
                    EditionTitle = match.Edition.Title,
                    AppId = r.AdamId,
                    BundleId = !string.IsNullOrEmpty(r.BundleId) ? r.BundleId : match.Edition.BundleId,
                    Category = match.App.Category,
                    CatalogAppId = match.App.Id,
                    VersionsCount = 1,
                    CheckedAt = DateTimeOffset.UtcNow,
                    PurchaseDate = r.PurchaseDate,
                    IconUrl = !string.IsNullOrEmpty(r.IconUrl) ? r.IconUrl : match.App.IconUrl
                });
            }
            else if (!string.IsNullOrEmpty(r.Title))
            {
                output.Add(new AccountLibraryItem
                {
                    Name = r.Title,
                    EditionTitle = "App Store",
                    AppId = r.AdamId,
                    BundleId = r.BundleId,
                    Category = "Покупки",
                    CatalogAppId = null,
                    VersionsCount = 1,
                    CheckedAt = DateTimeOffset.UtcNow,
                    PurchaseDate = r.PurchaseDate,
                    IconUrl = r.IconUrl
                });
            }
        }

        return output;
    }
}
