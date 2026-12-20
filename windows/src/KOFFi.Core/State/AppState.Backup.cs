using System.Text.Json;
using KOFFi.Core.Models;
using KOFFi.Core.Services;

namespace KOFFi.Core.State;

public sealed partial class AppState
{
    private const long MaxDumpFileBytes = 50L * 1024 * 1024; // 50 MB hard cap against OOM DoS

    /// <summary>
    /// Validates an Anisette server URL: requires https:// for remote hosts, allowing http:// strictly for loopback.
    /// Rejects whitespace, control/newline characters, and oversized strings.
    /// </summary>
    public static string? SanitizeAnisetteUrl(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var candidate = raw.Trim();
        if (candidate.Length > 512 || candidate.Any(c => char.IsWhiteSpace(c) || char.IsControl(c)))
            return null;

        if (!Uri.TryCreate(candidate, UriKind.Absolute, out var uri) || string.IsNullOrEmpty(uri.Host))
            return null;

        if (uri.Scheme == Uri.UriSchemeHttps)
            return candidate;

        if (uri.Scheme == Uri.UriSchemeHttp && uri.IsLoopback)
            return candidate;

        return null;
    }

    /// <summary>
    /// Validates a persisted local or VM-host path before any File.Exists / Directory.Exists / Process.Start call.
    /// Rejects CLI flag prefixes, control characters, Windows device namespace paths, and remote SMB/WebDAV UNC shares
    /// (preventing NTLMv2 hash harvesting and remote binary execution while preserving Parallels/VM host folders).
    /// </summary>
    public static string? SanitizeLocalPath(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var candidate = raw.Trim();
        if (candidate.Length > 1024 || candidate.StartsWith('-') || candidate.Any(char.IsControl))
            return null;

        if (candidate.Contains("://", StringComparison.Ordinal))
            return null;

        if (candidate.StartsWith(@"\\", StringComparison.Ordinal) || candidate.StartsWith("//", StringComparison.Ordinal))
        {
            var norm = candidate.Replace('/', '\\');
            if (norm.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase))
            {
                return IsAllowedLocalOrVmUncHost(norm[@"\\?\UNC\".Length..]) ? candidate : null;
            }
            if (norm.StartsWith(@"\\?\", StringComparison.Ordinal))
            {
                var rest = norm[@"\\?\".Length..];
                return (rest.Length >= 3 && char.IsAsciiLetter(rest[0]) && rest[1] == ':' && rest[2] == '\\')
                    ? candidate
                    : null;
            }
            if (norm.StartsWith(@"\\.\", StringComparison.Ordinal))
            {
                return null;
            }
            return IsAllowedLocalOrVmUncHost(norm[2..]) ? candidate : null;
        }

        return candidate;
    }

    private static bool IsAllowedLocalOrVmUncHost(string hostAndRest)
    {
        int slash = hostAndRest.IndexOf('\\');
        var host = (slash >= 0 ? hostAndRest[..slash] : hostAndRest).Trim();
        if (string.IsNullOrEmpty(host)) return false;

        return host.Equals("Mac", StringComparison.OrdinalIgnoreCase) ||
               host.Equals("psf", StringComparison.OrdinalIgnoreCase) ||
               host.Equals("localhost", StringComparison.OrdinalIgnoreCase) ||
               host.Equals("127.0.0.1", StringComparison.Ordinal) ||
               host.Equals("vboxsvr", StringComparison.OrdinalIgnoreCase) ||
               host.Equals("vmware-host", StringComparison.OrdinalIgnoreCase);
    }

    public void ExportSafeDump(string filePath)
    {
        var safeAccounts = Accounts.Select(a => new DumpAccountEntry
        {
            Id = a.Id,
            Label = a.Label,
            Email = a.Email,
            Region = a.Region
        }).ToList();

        var safeHistory = SignedRecords.Select(r => new DumpSignedRecord
        {
            AppName = r.AppName,
            AccountEmail = r.AccountEmail,
            IsPaidDev = r.IsPaidDev,
            SignedAt = r.SignedAt,
            ExpiresAt = r.ExpiresAt
        }).ToList();

        var dump = new KoffiConfigDump
        {
            SchemaVersion = 2,
            AppName = "KOFFi",
            ExportedAt = DateTimeOffset.UtcNow,
            Settings = new AppSettingsStore
            {
                AnisetteServerURL = AnisetteServerUrl,
                InstallAfterDownload = InstallAfterDownload,
                LastCatalogSync = LastCatalogSync,
                ActiveAccountId = null
            },
            Accounts = safeAccounts,
            Catalog = Catalog.ToList(),
            SignedHistory = safeHistory
        };

        var tmp = filePath + ".tmp";
        try
        {
            var json = JsonSerializer.Serialize(dump, DumpJsonOptions);
            File.WriteAllText(tmp, json);
            AtomicFileOperations.MoveWithRetry(tmp, filePath);
            StatusText = $"Дамп сохранён: {Path.GetFileName(filePath)}";
        }
        catch
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            StatusText = "Не удалось сохранить дамп";
        }
    }

    public void ImportSafeDump(string filePath, bool replaceExisting)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(filePath) || !File.Exists(filePath))
            {
                StatusText = "Файл дампа не найден";
                return;
            }

            var fileInfo = new FileInfo(filePath);
            if (fileInfo.Length <= 0 || fileInfo.Length > MaxDumpFileBytes)
            {
                StatusText = fileInfo.Length > MaxDumpFileBytes
                    ? "Файл дампа слишком велик (лимит 50 МБ)"
                    : "Не удалось прочитать файл дампа";
                return;
            }

            var json = File.ReadAllText(filePath);
            var dump = JsonSerializer.Deserialize<KoffiConfigDump>(json, DumpJsonOptions);
            if (dump is null)
            {
                StatusText = "Не удалось прочитать файл дампа";
                return;
            }

            var cleanAnisette = SanitizeAnisetteUrl(dump.Settings?.AnisetteServerURL);
            if (cleanAnisette is not null)
            {
                AnisetteServerUrl = cleanAnisette;
            }
            if (dump.Settings is not null)
            {
                InstallAfterDownload = dump.Settings.InstallAfterDownload;
            }

            // Sanitize & deduplicate imported accounts by email
            var cleanImportedAccounts = new List<DumpAccountEntry>();
            var seenImportedEmails = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var rawAcc in dump.Accounts ?? [])
            {
                var email = (rawAcc.Email ?? "").Trim();
                if (string.IsNullOrEmpty(email) || email.Length > 254 || email.StartsWith('-') || !email.Contains('@') ||
                    email.Any(c => char.IsWhiteSpace(c) || char.IsControl(c)))
                    continue;

                if (!seenImportedEmails.Add(email)) continue;

                var reg = (rawAcc.Region ?? "").Trim().ToUpperInvariant();
                if (reg.Length != 2 || !reg.All(char.IsAsciiLetter)) reg = "RU";

                var lbl = (rawAcc.Label ?? "").Trim();
                if (string.IsNullOrEmpty(lbl)) lbl = email;

                cleanImportedAccounts.Add(new DumpAccountEntry
                {
                    Id = rawAcc.Id == Guid.Empty ? Guid.NewGuid() : rawAcc.Id,
                    Label = lbl,
                    Email = email,
                    Region = reg
                });
            }

            var idMap = new Dictionary<Guid, Guid>();
            int addedAccounts = 0;

            if (replaceExisting)
            {
                var existingByEmail = new Dictionary<string, AppleAccountProfile>(StringComparer.OrdinalIgnoreCase);
                foreach (var a in Accounts)
                {
                    if (!existingByEmail.TryGetValue(a.Email, out var cur) || (!cur.HasStoredToken && a.HasStoredToken))
                        existingByEmail[a.Email] = a;
                }

                foreach (var oldAcc in Accounts.Where(a => !seenImportedEmails.Contains(a.Email)).ToList())
                {
                    Vault.DeleteAccountData(oldAcc.Id);
                    Platform.DeleteAccountWebData(oldAcc.Id);
                    AccountLibraries.Remove(oldAcc.Id.ToString());
                    var prefix = $"{oldAcc.Id}::";
                    foreach (var k in OwnershipCache.Keys.Where(k => k.StartsWith(prefix, StringComparison.Ordinal)).ToList())
                    {
                        OwnershipCache.Remove(k);
                    }
                }

                var rebuilt = new List<AppleAccountProfile>();
                foreach (var entry in cleanImportedAccounts)
                {
                    if (existingByEmail.TryGetValue(entry.Email, out var existing))
                    {
                        var copy = existing.Clone();
                        copy.Label = entry.Label;
                        copy.Region = entry.Region;
                        idMap[entry.Id] = copy.Id;
                        rebuilt.Add(copy);
                    }
                    else
                    {
                        var fresh = new AppleAccountProfile
                        {
                            Id = entry.Id,
                            Label = entry.Label,
                            Email = entry.Email,
                            Region = entry.Region,
                            HasStoredToken = false
                        };
                        idMap[entry.Id] = fresh.Id;
                        rebuilt.Add(fresh);
                        addedAccounts++;
                    }
                }

                Accounts.Clear();
                foreach (var a in rebuilt) Accounts.Add(a);
            }
            else
            {
                foreach (var entry in cleanImportedAccounts)
                {
                    var existing = Accounts.FirstOrDefault(a => string.Equals(a.Email, entry.Email, StringComparison.OrdinalIgnoreCase));
                    if (existing is not null)
                    {
                        idMap[entry.Id] = existing.Id;
                    }
                    else
                    {
                        var fresh = new AppleAccountProfile
                        {
                            Id = entry.Id,
                            Label = entry.Label,
                            Email = entry.Email,
                            Region = entry.Region,
                            HasStoredToken = false
                        };
                        idMap[entry.Id] = fresh.Id;
                        Accounts.Add(fresh);
                        addedAccounts++;
                    }
                }
            }

            if (!ActiveAccountId.HasValue || !Accounts.Any(a => a.Id == ActiveAccountId.Value))
            {
                ActiveAccountId = Accounts.FirstOrDefault(a => a.HasStoredToken)?.Id ?? Accounts.FirstOrDefault()?.Id;
            }

            var validAccountIds = new HashSet<Guid>(Accounts.Select(a => a.Id));
            var cleanCatalog = new List<CatalogApp>();

            foreach (var item in dump.Catalog ?? [])
            {
                item.NormalizeLegacyFields();
                item.Name = (item.Name ?? "").Trim();
                if (string.IsNullOrEmpty(item.Name)) continue;

                item.IconUrl = CatalogParser.NormalizeHttpsUrl(item.IconUrl);

                var validEditions = new List<AppEdition>();
                foreach (var ed in item.Editions)
                {
                    var cleanAppId = (ed.AppId ?? "").Trim();
                    var cleanBundle = (ed.BundleId ?? "").Trim();
                    bool okAppId = CatalogParser.IsValidAppId(cleanAppId);
                    bool okBundle = CatalogParser.IsValidBundleId(cleanBundle);
                    if (!okAppId && !okBundle) continue;

                    ed.AppId = okAppId ? cleanAppId : "";
                    ed.BundleId = okBundle ? cleanBundle : "";
                    if (ed.FileSizeBytes < 0) ed.FileSizeBytes = 0;
                    validEditions.Add(ed);
                }

                if (validEditions.Count == 0) continue;
                item.Editions = validEditions;

                if (item.PreferredAccountId.HasValue)
                {
                    if (idMap.TryGetValue(item.PreferredAccountId.Value, out var mapped) && validAccountIds.Contains(mapped))
                    {
                        item.PreferredAccountId = mapped;
                    }
                    else if (!validAccountIds.Contains(item.PreferredAccountId.Value))
                    {
                        item.PreferredAccountId = null;
                    }
                }

                cleanCatalog.Add(item);
            }

            int addedApps = 0;
            if (replaceExisting)
            {
                Catalog.Clear();
                foreach (var app in cleanCatalog) Catalog.Add(app);
                addedApps = cleanCatalog.Count;
            }
            else
            {
                foreach (var app in cleanCatalog)
                {
                    if (!Catalog.Any(c => c.Id == app.Id || string.Equals(c.Name, app.Name, StringComparison.OrdinalIgnoreCase)))
                    {
                        Catalog.Add(app);
                        addedApps++;
                    }
                }
            }

            var importedHistory = (dump.SignedHistory ?? [])
                .Where(r => !string.IsNullOrWhiteSpace(r.AppName) && !string.IsNullOrWhiteSpace(r.AccountEmail))
                .Select(r => new SignedAppRecord
                {
                    AppName = r.AppName.Trim(),
                    IpaPath = "",
                    AccountEmail = r.AccountEmail.Trim(),
                    IsPaidDev = r.IsPaidDev,
                    SignedAt = r.SignedAt,
                    ExpiresAt = r.ExpiresAt
                }).ToList();

            if (replaceExisting)
            {
                SignedRecords.Clear();
                foreach (var r in importedHistory) SignedRecords.Add(r);
            }
            else
            {
                foreach (var rec in importedHistory)
                {
                    bool exists = SignedRecords.Any(r =>
                        r.AppName == rec.AppName &&
                        string.Equals(r.AccountEmail, rec.AccountEmail, StringComparison.OrdinalIgnoreCase) &&
                        Math.Abs((r.SignedAt - rec.SignedAt).TotalSeconds) < 5);
                    if (!exists) SignedRecords.Add(rec);
                }
            }

            SaveSettings();
            SaveAccounts();
            SaveCatalog();
            SaveSignedRecords();
            SaveAccountLibraries();
            SaveOwnershipCache();
            StatusText = $"Дамп загружен: +{addedApps} прил., +{addedAccounts} акк.";
        }
        catch
        {
            StatusText = "Не удалось прочитать файл дампа";
        }
    }
}
