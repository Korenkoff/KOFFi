using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using KOFFi.Core.Models;

namespace KOFFi.Core.Services;

public sealed record AvailabilityMeta(
    bool IsAvailable,
    string? IconUrl = null,
    string Version = "",
    string BundleId = "",
    long FileSizeBytes = 0,
    string MinOS = ""
);

public static partial class CatalogParser
{
    private static readonly HashSet<string> TruthyStrings = new(StringComparer.OrdinalIgnoreCase)
    {
        "ok", "available", "live", "true", "yes", "online", "active"
    };

    private static readonly HashSet<string> TruthyKeys = new(StringComparer.OrdinalIgnoreCase)
    {
        "st", "available", "ok", "alive", "instore", "live", "status", "ru", "us", "found"
    };

    public static Dictionary<string, AvailabilityMeta> ParseAvailabilityJson(byte[] data)
    {
        var result = new Dictionary<string, AvailabilityMeta>(StringComparer.Ordinal);
        if (data.Length == 0) return result;

        try
        {
            using var doc = JsonDocument.Parse(data);
            Inspect(doc.RootElement, result);
        }
        catch
        {
            // Ignore invalid JSON
        }

        return result;
    }

    private static bool IsTruthyValue(JsonElement v)
    {
        switch (v.ValueKind)
        {
            case JsonValueKind.True:
                return true;
            case JsonValueKind.False:
                return false;
            case JsonValueKind.String:
                return TruthyStrings.Contains(v.GetString() ?? "");
            case JsonValueKind.Object:
                if (v.TryGetProperty("st", out var stProp) && (stProp.ValueKind == JsonValueKind.True || stProp.ValueKind == JsonValueKind.False))
                {
                    return stProp.GetBoolean();
                }

                foreach (var prop in v.EnumerateObject())
                {
                    var dl = prop.Name.ToLowerInvariant();
                    if (dl.Contains("del") || dl.Contains("unavail") || dl.Contains("dead") || dl.Contains("error"))
                        continue;
                    if (TruthyKeys.Contains(dl) && IsTruthyValue(prop.Value))
                        return true;
                }
                return false;
            default:
                return false;
        }
    }

    private static string StringField(JsonElement obj, params string[] keys)
    {
        foreach (var key in keys)
        {
            if (!obj.TryGetProperty(key, out var val)) continue;
            if (val.ValueKind == JsonValueKind.String)
            {
                var s = val.GetString();
                if (!string.IsNullOrEmpty(s)) return s;
            }
            else if (val.ValueKind == JsonValueKind.Number)
            {
                return val.GetRawText();
            }
        }
        return "";
    }

    private static long LongField(JsonElement obj, params string[] keys)
    {
        foreach (var key in keys)
        {
            if (obj.TryGetProperty(key, out var val) && val.ValueKind == JsonValueKind.Number && val.TryGetInt64(out var n))
            {
                return Math.Max(0, n);
            }
        }
        return 0;
    }

    private static AvailabilityMeta ParseMeta(JsonElement value)
    {
        var live = IsTruthyValue(value);
        if (value.ValueKind != JsonValueKind.Object)
        {
            return new AvailabilityMeta(live);
        }

        var icon = StringField(value, "i", "icon", "artworkUrl");
        if (icon.StartsWith("http://", StringComparison.OrdinalIgnoreCase))
        {
            icon = "https://" + icon["http://".Length..];
        }

        var version = StringField(value, "v", "version");
        var bundleId = StringField(value, "b", "bundleId");
        var minOS = StringField(value, "m", "minOS", "minimumOsVersion");
        var size = LongField(value, "s", "size");

        return new AvailabilityMeta(
            IsAvailable: live,
            IconUrl: string.IsNullOrEmpty(icon) ? null : icon,
            Version: version,
            BundleId: bundleId,
            FileSizeBytes: size,
            MinOS: minOS
        );
    }

    private static void Inspect(JsonElement obj, Dictionary<string, AvailabilityMeta> result)
    {
        if (obj.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in obj.EnumerateArray())
            {
                if (item.ValueKind == JsonValueKind.String)
                {
                    var s = item.GetString() ?? "";
                    if (s.Length >= 6 && s.All(char.IsAsciiDigit))
                    {
                        result[s] = new AvailabilityMeta(true);
                    }
                }
                else if (item.ValueKind == JsonValueKind.Object)
                {
                    Inspect(item, result);
                }
            }
        }
        else if (obj.ValueKind == JsonValueKind.Object)
        {
            foreach (var prop in obj.EnumerateObject())
            {
                var kl = prop.Name.ToLowerInvariant();
                if (kl.Contains("deleted") || kl.Contains("removed") || kl.Contains("unavailable") || kl.Contains("dead"))
                    continue;

                if (prop.Name.Length >= 6 && prop.Name.All(char.IsAsciiDigit))
                {
                    var meta = ParseMeta(prop.Value);
                    if (meta.IsAvailable || meta.IconUrl is not null || !string.IsNullOrEmpty(meta.Version) || !string.IsNullOrEmpty(meta.BundleId))
                    {
                        result[prop.Name] = meta;
                    }
                }
                else if (prop.Value.ValueKind is JsonValueKind.Object or JsonValueKind.Array)
                {
                    Inspect(prop.Value, result);
                }
            }
        }
    }

    public static void ApplyAvailabilityMeta(Dictionary<string, AvailabilityMeta> metaMap, List<CatalogApp> apps)
    {
        if (metaMap.Count == 0) return;

        foreach (var app in apps)
        {
            foreach (var ed in app.Editions)
            {
                if (!string.IsNullOrEmpty(ed.AppId) && metaMap.TryGetValue(ed.AppId, out var meta))
                {
                    ed.IsAvailableInStore = meta.IsAvailable;
                    if (!string.IsNullOrEmpty(meta.Version)) ed.Version = meta.Version;
                    if (!string.IsNullOrEmpty(meta.BundleId)) ed.BundleId = meta.BundleId;
                    if (meta.FileSizeBytes > 0) ed.FileSizeBytes = meta.FileSizeBytes;
                    if (!string.IsNullOrEmpty(meta.MinOS)) ed.MinOS = meta.MinOS;
                }
                else
                {
                    ed.IsAvailableInStore = false;
                }
            }

            app.Editions.Sort((a, b) =>
            {
                if (a.IsAvailableInStore != b.IsAvailableInStore)
                    return a.IsAvailableInStore ? -1 : 1;
                var idA = long.TryParse(a.AppId, out var la) ? la : 0;
                var idB = long.TryParse(b.AppId, out var lb) ? lb : 0;
                return idB.CompareTo(idA);
            });

            if (string.IsNullOrEmpty(app.IconUrl))
            {
                foreach (var ed in app.Editions)
                {
                    if (metaMap.TryGetValue(ed.AppId, out var m) && !string.IsNullOrEmpty(m.IconUrl))
                    {
                        app.IconUrl = NormalizeHttpsUrl(m.IconUrl);
                        break;
                    }
                }
            }
            else
            {
                app.IconUrl = NormalizeHttpsUrl(app.IconUrl);
            }
        }
    }

    public static List<CatalogApp> ParseOpenCatalogText(string text, string defaultCategory)
    {
        var currentCategory = defaultCategory;
        var brandOrder = new List<string>();
        var brandMap = new Dictionary<string, CatalogApp>(StringComparer.Ordinal);

        using var reader = new StringReader(text);
        string? rawLine;
        while ((rawLine = reader.ReadLine()) is not null)
        {
            var line = rawLine.Trim();
            if (string.IsNullOrEmpty(line)) continue;
            if (line.StartsWith("##", StringComparison.Ordinal))
            {
                var cat = line[2..].Trim();
                if (!string.IsNullOrEmpty(cat)) currentCategory = cat;
                continue;
            }
            if (line.StartsWith('#')) continue;

            var pipeParts = line.Split('|', 3);
            var leftPart = pipeParts[0].Trim();
            var keywords = "";
            var addedDate = "";
            if (pipeParts.Length >= 3)
            {
                keywords = pipeParts[1].Trim();
                addedDate = pipeParts[2].Trim();
            }
            else if (pipeParts.Length == 2)
            {
                var second = pipeParts[1].Trim();
                if (DateOnlyRegex().IsMatch(second))
                {
                    addedDate = second;
                }
                else
                {
                    keywords = second;
                }
            }

            var colonIdx = leftPart.LastIndexOf(':');
            if (colonIdx <= 0) continue;

            var rawName = leftPart[..colonIdx].Trim();
            var rawId = leftPart[(colonIdx + 1)..].Trim();
            if (string.IsNullOrEmpty(rawName) || string.IsNullOrEmpty(rawId)) continue;

            var isNumeric = rawId.All(char.IsAsciiDigit);
            var appId = isNumeric ? rawId : "";
            var bundleId = isNumeric ? "" : rawId;

            var brandName = rawName;
            var editionTitle = "Основная версия";
            if (rawName.EndsWith(')'))
            {
                var openIdx = rawName.LastIndexOf('(');
                if (openIdx > 0)
                {
                    var inside = rawName[(openIdx + 1)..^1].Trim();
                    var before = rawName[..openIdx].Trim();
                    if (!string.IsNullOrEmpty(before) && !string.IsNullOrEmpty(inside))
                    {
                        brandName = before;
                        editionTitle = inside;
                    }
                }
            }

            var key = brandName.ToLowerInvariant();
            var safeEdSlug = NonSlugCharsRegex().Replace(editionTitle.ToLowerInvariant(), "_");
            var edition = new AppEdition
            {
                Id = $"ed_{rawId}_{safeEdSlug}",
                Title = editionTitle,
                AppId = appId,
                BundleId = bundleId,
                AddedDate = addedDate
            };

            if (brandMap.TryGetValue(key, out var existing))
            {
                if (!existing.Editions.Any(e => e.AppId == appId && e.BundleId == bundleId))
                {
                    existing.Editions.Add(edition);
                }

                if (!string.IsNullOrEmpty(keywords) &&
                    !existing.SearchKeywords.Contains(keywords, StringComparison.OrdinalIgnoreCase))
                {
                    existing.SearchKeywords = string.IsNullOrEmpty(existing.SearchKeywords)
                        ? keywords
                        : $"{existing.SearchKeywords}, {keywords}";
                }
            }
            else
            {
                var slug = "open_" + NonSlugCharsRegex().Replace(key, "_");
                var app = new CatalogApp
                {
                    Id = slug,
                    Name = brandName,
                    Category = currentCategory,
                    Editions = [edition],
                    SearchKeywords = keywords
                };
                brandOrder.Add(key);
                brandMap[key] = app;
            }
        }

        return brandOrder.Select(k => brandMap[k]).ToList();
    }

    public static (List<CatalogApp> Apps, Dictionary<string, AvailabilityMeta> Availability) BuildAppsFromSources(
        byte[]? catalogTxtData,
        byte[]? appsListData,
        byte[]? availData)
    {
        var availMap = availData is not null
            ? ParseAvailabilityJson(availData)
            : new Dictionary<string, AvailabilityMeta>(StringComparer.Ordinal);

        var openApps = new List<CatalogApp>();
        if (catalogTxtData is not null)
        {
            var txt = Encoding.UTF8.GetString(catalogTxtData);
            openApps = ParseOpenCatalogText(txt, "Банки РФ");
        }

        if (appsListData is not null)
        {
            var txt = Encoding.UTF8.GetString(appsListData);
            var extra = ParseOpenCatalogText(txt, "Популярные");
            var existingAppIds = new HashSet<string>(
                openApps.SelectMany(a => a.Editions).Select(e => e.AppId).Where(id => !string.IsNullOrEmpty(id)),
                StringComparer.Ordinal);

            var nameIndex = new Dictionary<string, int>(StringComparer.Ordinal);
            for (int i = 0; i < openApps.Count; i++)
            {
                nameIndex[openApps[i].Name.ToLowerInvariant()] = i;
            }

            foreach (var item in extra)
            {
                var newEditions = item.Editions
                    .Where(e => !string.IsNullOrEmpty(e.AppId) && !existingAppIds.Contains(e.AppId))
                    .ToList();
                if (newEditions.Count == 0) continue;

                foreach (var ed in newEditions) existingAppIds.Add(ed.AppId);

                var lowerName = item.Name.ToLowerInvariant();
                if (nameIndex.TryGetValue(lowerName, out var idx))
                {
                    openApps[idx].Editions.AddRange(newEditions);
                }
                else
                {
                    item.Editions = newEditions;
                    nameIndex[lowerName] = openApps.Count;
                    openApps.Add(item);
                }
            }
        }

        ApplyAvailabilityMeta(availMap, openApps);
        if (availMap.Count == 0)
        {
            foreach (var app in openApps)
            {
                app.Editions.Sort((a, b) =>
                {
                    var idA = long.TryParse(a.AppId, out var la) ? la : 0;
                    var idB = long.TryParse(b.AppId, out var lb) ? lb : 0;
                    return idB.CompareTo(idA);
                });
            }
        }

        return (openApps, availMap);
    }

    public static string? NormalizeHttpsUrl(string? url)
    {
        if (string.IsNullOrWhiteSpace(url)) return null;
        var s = url.Trim();
        if (s.StartsWith("//", StringComparison.Ordinal)) s = "https:" + s;
        else if (s.StartsWith("http://", StringComparison.OrdinalIgnoreCase)) s = "https://" + s["http://".Length..];
        return Uri.TryCreate(s, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps ? s : null;
    }

    public static bool IsNewerVersion(string latest, string current)
    {
        var a = StripLeadingVersionPrefix(latest);
        var b = StripLeadingVersionPrefix(current);
        if (string.IsNullOrEmpty(a) || string.IsNullOrEmpty(b) || string.Equals(a, b, StringComparison.OrdinalIgnoreCase))
            return false;

        var partsA = ParseVersionParts(a);
        var partsB = ParseVersionParts(b);
        var maxCount = Math.Max(partsA.Length, partsB.Length);
        for (int i = 0; i < maxCount; i++)
        {
            var va = i < partsA.Length ? partsA[i] : 0;
            var vb = i < partsB.Length ? partsB[i] : 0;
            if (va != vb) return va > vb;
        }
        return false;
    }

    private static string StripLeadingVersionPrefix(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        var s = raw.Trim();
        while (s.Length > 0 && (s[0] == 'v' || s[0] == 'V' || char.IsWhiteSpace(s[0])))
        {
            s = s[1..];
        }
        return s;
    }

    private static int[] ParseVersionParts(string ver)
    {
        var splits = ver.Split('.');
        var nums = new int[splits.Length];
        for (int i = 0; i < splits.Length; i++)
        {
            var part = splits[i];
            int len = 0;
            while (len < part.Length && char.IsAsciiDigit(part[len])) len++;
            nums[i] = len > 0 && int.TryParse(part[..len], out var n) ? n : 0;
        }
        return nums;
    }

    public static bool IsValidAppId(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var s = raw.Trim();
        return s.Length is >= 5 and <= 15 && s.All(char.IsAsciiDigit);
    }

    public static bool IsValidBundleId(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var s = raw.Trim();
        if (s.StartsWith('-') || s.Length > 200) return false;
        return BundleIdRegex().IsMatch(s);
    }

    public static bool IsValidDeviceUdid(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var s = raw.Trim();
        if (s.Length is < 8 or > 64 || s.StartsWith('-')) return false;
        foreach (char c in s)
        {
            if (!char.IsAsciiLetterOrDigit(c) && c != '-') return false;
        }
        return true;
    }

    public static (string AppId, string BundleId)? ParseManualIdentifier(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var trimmed = raw.Trim();

        var m = AppStoreIdRegex().Match(trimmed);
        if (m.Success)
        {
            var appId = m.Groups[1].Value;
            if (IsValidAppId(appId)) return (appId, "");
        }

        if (IsValidAppId(trimmed)) return (trimmed, "");

        if (!trimmed.Contains("://", StringComparison.Ordinal) &&
            !trimmed.Contains('/', StringComparison.Ordinal) &&
            IsValidBundleId(trimmed))
        {
            return ("", trimmed);
        }

        return null;
    }

    [GeneratedRegex(@"^\d{4}-\d{2}-\d{2}$")]
    private static partial Regex DateOnlyRegex();

    [GeneratedRegex(@"[^a-zа-яё0-9]+")]
    private static partial Regex NonSlugCharsRegex();

    [GeneratedRegex(@"^[A-Za-z0-9._-]+$")]
    private static partial Regex BundleIdRegex();

    [GeneratedRegex(@"id(\d{5,15})")]
    private static partial Regex AppStoreIdRegex();
}
