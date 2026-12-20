using System.Text.Json;
using KOFFi.Core.Models;
using KOFFi.Core.Services;

namespace KOFFi.Core.State;

public sealed partial class AppState
{
    internal void RebuildAccountLibraryIndices()
    {
        var appIdsMap = new Dictionary<string, HashSet<string>>(AccountLibraries.Count, StringComparer.Ordinal);
        var bundlesMap = new Dictionary<string, HashSet<string>>(AccountLibraries.Count, StringComparer.Ordinal);

        foreach (var (accKey, items) in AccountLibraries)
        {
            var ids = new HashSet<string>(StringComparer.Ordinal);
            var bundles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var item in items)
            {
                if (!string.IsNullOrEmpty(item.AppId)) ids.Add(item.AppId);
                if (!string.IsNullOrEmpty(item.BundleId)) bundles.Add(item.BundleId);
            }
            appIdsMap[accKey] = ids;
            bundlesMap[accKey] = bundles;
        }

        OwnedAppIdsByAccount = appIdsMap;
        OwnedBundleIdsByAccount = bundlesMap;
    }

    public static string OwnershipKey(Guid accountId, string appId, string bundleId)
    {
        var target = !string.IsNullOrEmpty(appId) ? appId : bundleId.ToLowerInvariant();
        return $"{accountId}::{target}";
    }

    public OwnershipCheckState GetOwnershipState(Guid? accountId, AppEdition edition)
    {
        if (!accountId.HasValue) return OwnershipCheckState.Unknown;
        var key = OwnershipKey(accountId.Value, edition.AppId, edition.BundleId);
        if (CheckingOwnershipKeys.Contains(key)) return OwnershipCheckState.Checking;
        if (OwnershipCache.TryGetValue(key, out var cached))
            return cached ? OwnershipCheckState.Owned : OwnershipCheckState.NotOwned;

        var accKey = accountId.Value.ToString();
        if (!string.IsNullOrEmpty(edition.AppId) &&
            OwnedAppIdsByAccount.TryGetValue(accKey, out var ids) &&
            ids.Contains(edition.AppId))
            return OwnershipCheckState.Owned;

        if (!string.IsNullOrEmpty(edition.BundleId) &&
            OwnedBundleIdsByAccount.TryGetValue(accKey, out var bundles) &&
            bundles.Contains(edition.BundleId))
            return OwnershipCheckState.Owned;

        return OwnershipCheckState.Unknown;
    }

    public int LibraryCount(AppleAccountProfile account)
    {
        return AccountLibraries.TryGetValue(account.Id.ToString(), out var list) ? list.Count : 0;
    }

    public List<AccountLibraryItem> LibraryItems(AppleAccountProfile account)
    {
        if (!AccountLibraries.TryGetValue(account.Id.ToString(), out var list))
            return [];
        return list.OrderBy(i => i.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    public void RecordOwnedInLibrary(
        AppleAccountProfile account,
        string name,
        string editionTitle,
        string appId,
        string bundleId,
        string category,
        string? catalogAppId,
        int versionsCount)
    {
        var key = OwnershipKey(account.Id, appId, bundleId);
        OwnershipCache[key] = true;

        var accKey = account.Id.ToString();
        if (!AccountLibraries.TryGetValue(accKey, out var list))
        {
            list = [];
            AccountLibraries[accKey] = list;
        }

        var item = new AccountLibraryItem
        {
            Name = name,
            EditionTitle = editionTitle,
            AppId = appId,
            BundleId = bundleId,
            Category = category,
            CatalogAppId = catalogAppId,
            VersionsCount = Math.Max(1, versionsCount),
            CheckedAt = DateTimeOffset.UtcNow
        };

        var idx = list.FindIndex(x => x.Id == item.Id);
        if (idx >= 0) list[idx] = item;
        else list.Add(item);

        SaveAccountLibraries();
        SaveOwnershipCache();
    }

    public async Task<(bool? Owned, List<AppVersionItem> Versions)> CheckEditionInAccountLibraryAsync(
        CatalogApp app,
        AppEdition edition,
        AppleAccountProfile account,
        CancellationToken ct = default)
    {
        if (string.IsNullOrEmpty(IpatoolPath) || !account.HasStoredToken)
            return (null, []);

        var key = OwnershipKey(account.Id, edition.AppId, edition.BundleId);
        Platform.InvokeOnUI(() =>
        {
            CheckingOwnershipKeys.Add(key);
            OwnershipChanged?.Invoke();
        });

        try
        {
            var args = new List<string> { "--non-interactive", "--format", "json", "version", "list" };
            if (CatalogParser.IsValidAppId(edition.AppId))
            {
                args.Add("-i");
                args.Add(edition.AppId);
            }
            else if (CatalogParser.IsValidBundleId(edition.BundleId))
            {
                args.Add("-b");
                args.Add(edition.BundleId);
            }
            else
            {
                return (false, []);
            }

            var res = await Vault.WithActiveSessionAsync(account, IpatoolPath, env =>
                ShellEngine.Shared.RunAsync(IpatoolPath, args, envExtra: env, timeout: TimeSpan.FromSeconds(45), cancellationToken: ct), ct)
                .ConfigureAwait(false);

            var rawIds = new List<string>();
            if (res.ExitCode == 0)
            {
                try
                {
                    using var doc = ExtractJsonObject(res.Stdout) ?? ExtractJsonArray(res.Stdout);
                    if (doc is not null && doc.RootElement.ValueKind == JsonValueKind.Object)
                    {
                        foreach (var propName in new[] { "externalVersionIdentifiers", "versions", "versionIds" })
                        {
                            if (doc.RootElement.TryGetProperty(propName, out var arr) && arr.ValueKind == JsonValueKind.Array)
                            {
                                foreach (var el in arr.EnumerateArray())
                                {
                                    var s = el.ValueKind == JsonValueKind.String ? el.GetString() : el.GetRawText();
                                    if (!string.IsNullOrEmpty(s)) rawIds.Add(s);
                                }
                                break;
                            }
                        }
                    }
                    else if (doc is not null && doc.RootElement.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var el in doc.RootElement.EnumerateArray())
                        {
                            var s = el.ValueKind == JsonValueKind.String ? el.GetString() : el.GetRawText();
                            if (!string.IsNullOrEmpty(s)) rawIds.Add(s);
                        }
                    }
                }
                catch { }

                if (rawIds.Count == 0)
                {
                    rawIds = res.Stdout
                        .Split([' ', '\t', '\r', '\n', ',', '"', '[', ']'], StringSplitOptions.RemoveEmptyEntries)
                        .Where(s => s.Length >= 6 && s.All(char.IsAsciiDigit))
                        .ToList();
                }
            }

            if (res.ExitCode == 0 && rawIds.Count > 0)
            {
                await Platform.InvokeOnUIAsync(() =>
                    RecordOwnedInLibrary(account, app.Name, edition.Title, edition.AppId, edition.BundleId, app.Category, app.Id, rawIds.Count))
                    .ConfigureAwait(false);

                var ordered = rawIds.AsEnumerable().Reverse().Take(25).Select(id => new AppVersionItem { VersionId = id }).ToList();
                return (true, ordered);
            }

            var combined = res.Stdout + "\n" + res.Stderr;
            var kind = ErrorDiagnostics.ClassifyIpatoolError(combined);
            if ((res.ExitCode == 0 && rawIds.Count == 0) || kind == IpatoolErrorKind.NotOwned)
            {
                await Platform.InvokeOnUIAsync(() =>
                {
                    OwnershipCache[key] = false;
                    SaveOwnershipCache();
                }).ConfigureAwait(false);
                return (false, []);
            }

            if (kind == IpatoolErrorKind.AuthExpired)
            {
                Log($"Сессия «{account.Label}» истекла при проверке {edition.AppId}");
            }
            return (null, []);
        }
        catch (OperationCanceledException)
        {
            return (null, []);
        }
        catch (Exception ex)
        {
            Log($"Ошибка проверки {edition.AppId}: {ex.Message}");
            return (null, []);
        }
        finally
        {
            Platform.InvokeOnUI(() =>
            {
                CheckingOwnershipKeys.Remove(key);
                OwnershipChanged?.Invoke();
            });
        }
    }

    public async Task<Dictionary<string, (string DisplayVersion, string ReleaseDate)>> ResolveVersionMetadataAsync(
        AppEdition edition,
        IReadOnlyList<string> versionIds,
        AppleAccountProfile account,
        CancellationToken ct = default)
    {
        var resolved = new Dictionary<string, (string, string)>(StringComparer.Ordinal);
        if (string.IsNullOrEmpty(IpatoolPath) || !account.HasStoredToken || versionIds.Count == 0)
            return resolved;

        string[] idFlag;
        if (CatalogParser.IsValidAppId(edition.AppId)) idFlag = ["-i", edition.AppId];
        else if (CatalogParser.IsValidBundleId(edition.BundleId)) idFlag = ["-b", edition.BundleId];
        else return resolved;

        var targetIds = versionIds.Take(12).ToList();
        var toolPath = IpatoolPath;

        try
        {
            return await Vault.WithActiveSessionAsync(account, toolPath, async env =>
            {
                var map = new Dictionary<string, (string, string)>(StringComparer.Ordinal);
                var lockObj = new object();

                await Parallel.ForEachAsync(targetIds, new ParallelOptions
                {
                    MaxDegreeOfParallelism = 4,
                    CancellationToken = ct
                }, async (vid, token) =>
                {
                    try
                    {
                        var args = new List<string> { "--non-interactive", "--format", "json", "version", "meta" };
                        args.AddRange(idFlag);
                        args.Add("--version-id");
                        args.Add(vid);

                        var res = await ShellEngine.Shared.RunAsync(toolPath, args, envExtra: env, timeout: TimeSpan.FromSeconds(15), cancellationToken: token)
                            .ConfigureAwait(false);
                        if (res.ExitCode != 0 && !token.IsCancellationRequested)
                        {
                            // Retry once after brief backoff in case parallel ipatool.exe processes contended on credentials.json
                            await Task.Delay(80, token).ConfigureAwait(false);
                            res = await ShellEngine.Shared.RunAsync(toolPath, args, envExtra: env, timeout: TimeSpan.FromSeconds(15), cancellationToken: token)
                                .ConfigureAwait(false);
                        }
                        if (res.ExitCode == 0)
                        {
                            var parsed = ParseVersionMetaJson(res.Stdout);
                            if (parsed.HasValue && !string.IsNullOrEmpty(parsed.Value.DisplayVersion))
                            {
                                lock (lockObj)
                                {
                                    map[vid] = parsed.Value;
                                }
                            }
                        }
                    }
                    catch { }
                }).ConfigureAwait(false);

                return map;
            }, ct).ConfigureAwait(false);
        }
        catch
        {
            return resolved;
        }
    }

    public static (string DisplayVersion, string ReleaseDate)? ParseVersionMetaJson(string raw)
    {
        try
        {
            using var doc = ExtractJsonObject(raw);
            if (doc is null) return null;
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;

            string[] verKeys = ["version_string", "bundle_short_version", "bundleShortVersionString", "displayVersion", "display_version", "version", "bundle_version"];
            var ver = "";
            foreach (var k in verKeys)
            {
                if (root.TryGetProperty(k, out var p) && p.ValueKind == JsonValueKind.String && p.GetString() is { Length: > 0 } s)
                {
                    ver = s;
                    break;
                }
            }

            string[] dateKeys = ["release_date", "releaseDate"];
            var date = "";
            foreach (var k in dateKeys)
            {
                if (root.TryGetProperty(k, out var p) && p.ValueKind == JsonValueKind.String && p.GetString() is { Length: > 0 } s)
                {
                    date = s;
                    break;
                }
            }

            return string.IsNullOrEmpty(ver) ? null : (ver, date);
        }
        catch
        {
            return null;
        }
    }

    public async Task<bool> CheckManualIdentifierInLibraryAsync(string name, string rawId, AppleAccountProfile account, CancellationToken ct = default)
    {
        var parsed = CatalogParser.ParseManualIdentifier(rawId);
        if (!parsed.HasValue) return false;

        var idTag = !string.IsNullOrEmpty(parsed.Value.AppId) ? parsed.Value.AppId : parsed.Value.BundleId;
        var edition = new AppEdition
        {
            Id = $"chk_{idTag}",
            Title = "Проверка",
            AppId = parsed.Value.AppId,
            BundleId = parsed.Value.BundleId
        };
        var app = new CatalogApp
        {
            Id = $"chk_{idTag}",
            Name = string.IsNullOrEmpty(name) ? idTag : name,
            Category = "Библиотека",
            Editions = [edition]
        };

        var res = await CheckEditionInAccountLibraryAsync(app, edition, account, ct).ConfigureAwait(false);
        return res.Owned == true;
    }

    public int IngestCapturedLibraryItems(IReadOnlyList<AccountLibraryItem> newItems, AppleAccountProfile account)
    {
        var accKey = account.Id.ToString();
        var existingList = AccountLibraries.TryGetValue(accKey, out var cur) ? cur : [];
        var merged = new Dictionary<string, AccountLibraryItem>(StringComparer.Ordinal);
        foreach (var e in existingList) merged[e.Id] = e;

        int addedCount = 0;
        bool didChange = false;

        foreach (var item in newItems)
        {
            if (merged.TryGetValue(item.Id, out var existing))
            {
                bool updated = false;
                if (existing.Name.StartsWith("App ID ", StringComparison.Ordinal) && !string.IsNullOrEmpty(item.Name))
                {
                    existing.Name = item.Name;
                    updated = true;
                }
                if (string.IsNullOrEmpty(existing.BundleId) && !string.IsNullOrEmpty(item.BundleId))
                {
                    existing.BundleId = item.BundleId;
                    updated = true;
                }
                if (string.IsNullOrEmpty(existing.IconUrl) && !string.IsNullOrEmpty(item.IconUrl))
                {
                    existing.IconUrl = item.IconUrl;
                    updated = true;
                }
                if (string.IsNullOrEmpty(existing.PurchaseDate) && !string.IsNullOrEmpty(item.PurchaseDate))
                {
                    existing.PurchaseDate = item.PurchaseDate;
                    updated = true;
                }
                if (existing.CatalogAppId is null && item.CatalogAppId is not null)
                {
                    existing.CatalogAppId = item.CatalogAppId;
                    updated = true;
                }
                if (updated) didChange = true;
            }
            else
            {
                merged[item.Id] = item;
                addedCount++;
                didChange = true;
            }

            var oKey = OwnershipKey(account.Id, item.AppId, item.BundleId);
            if (!OwnershipCache.TryGetValue(oKey, out var owned) || !owned)
            {
                OwnershipCache[oKey] = true;
                didChange = true;
            }
        }

        if (didChange)
        {
            AccountLibraries[accKey] = merged.Values.ToList();
            AccountLibraryError = "";
            SaveAccountLibraries();
            SaveOwnershipCache();
            if (addedCount > 0)
            {
                Log($"Перехвачено из Apple ID «{account.Label}»: +{addedCount}, всего в библиотеке: {merged.Count}");
            }
        }

        return merged.Count;
    }

    public async Task<LoginOutcome> AddAndLoginAccountAsync(
        string label,
        string email,
        string password,
        string region,
        string authCode,
        CancellationToken ct = default)
    {
        if (IsBusy) return LoginOutcome.Failed("Дождитесь завершения текущей операции.");
        if (string.IsNullOrEmpty(IpatoolPath)) return LoginOutcome.Failed("Движок ipatool не найден.");

        var cleanEmail = (email ?? "").Trim();
        var code = (authCode ?? "").Trim();
        if (string.IsNullOrEmpty(cleanEmail) || cleanEmail.StartsWith('-') || !cleanEmail.Contains('@'))
            return LoginOutcome.Failed("Укажите корректный email Apple Account.");
        if (!string.IsNullOrEmpty(code) && (code.StartsWith('-') || !code.All(char.IsAsciiDigit)))
            return LoginOutcome.Failed("Код 2FA должен состоять только из цифр.");

        Platform.InvokeOnUI(() =>
        {
            IsBusy = true;
            ProgressValue = null;
            ProgressDetail = "";
            CurrentOperationTitle = $"Вход в {cleanEmail}";
            StatusText = $"Входим в {cleanEmail}...";
        });

        try
        {
            var args = new List<string> { "--non-interactive", "auth", "login", "--email", cleanEmail, "--password", password };
            if (!string.IsNullOrEmpty(code))
            {
                args.Add("--auth-code");
                args.Add(code);
            }

            var (res, capturedToken) = await Vault.WithFileLoginSessionAsync(env =>
                ShellEngine.Shared.RunAsync(IpatoolPath, args, envExtra: env, timeout: TimeSpan.FromSeconds(60),
                    onLine: Log, cancellationToken: ct), ct).ConfigureAwait(false);

            if (res.ExitCode != 0)
            {
                var rawCombined = res.Stdout + "\n" + res.Stderr;
                var low = rawCombined.ToLowerInvariant();
                if (ErrorDiagnostics.IsTwoFactorPrompt(low))
                {
                    Platform.InvokeOnUI(() => StatusText = "Введите 6-значный код с вашего iPhone");
                    return LoginOutcome.NeedsTwoFactor();
                }
                if (ErrorDiagnostics.ClassifyIpatoolError(rawCombined) == IpatoolErrorKind.Transient)
                {
                    Platform.InvokeOnUI(() => StatusText = "Ошибка сети при входе в Apple Account");
                    return LoginOutcome.Failed("Нет связи с серверами Apple — проверьте интернет и попробуйте снова.");
                }
                Platform.InvokeOnUI(() => StatusText = "Неверный логин или пароль");
                return LoginOutcome.Failed("Проверьте email, пароль или код 2FA Apple Account.");
            }

            var existing = await Platform.InvokeOnUIAsync(() =>
                Accounts.FirstOrDefault(a => string.Equals(a.Email, cleanEmail, StringComparison.OrdinalIgnoreCase)))
                .ConfigureAwait(false);

            var profile = existing?.Clone() ?? new AppleAccountProfile
            {
                Label = string.IsNullOrWhiteSpace(label) ? cleanEmail : label.Trim(),
                Email = cleanEmail,
                Region = region
            };
            if (!string.IsNullOrWhiteSpace(label)) profile.Label = label.Trim();
            profile.Region = region;
            profile.LastUsed = DateTimeOffset.UtcNow;

            if (capturedToken is not { Length: > 0 })
            {
                Log($"Вход в {cleanEmail} завершился с кодом 0, но файл токена ipatool не был перехвачен.");
                await Platform.InvokeOnUIAsync(() => StatusText = "Не удалось сохранить токен сессии ipatool").ConfigureAwait(false);
                return LoginOutcome.Failed("Авторизация прошла, но не удалось перехватить токен сессии ipatool. Проверьте версию ipatool-rs и журнал событий.");
            }

            await Vault.SaveCapturedTokenAsync(capturedToken, profile.Id).ConfigureAwait(false);
            profile.HasStoredToken = true;
            profile.KeychainService = "ipatool-rs";
            profile.KeychainAccount = "account";

            await Platform.InvokeOnUIAsync(() =>
            {
                var idx = -1;
                for (int i = 0; i < Accounts.Count; i++)
                {
                    if (Accounts[i].Id == profile.Id) { idx = i; break; }
                }
                if (idx >= 0) Accounts[idx] = profile;
                else Accounts.Add(profile);

                ActiveAccountId = profile.Id;
                SaveAccounts();
                StatusText = $"Аккаунт «{profile.Label}» готов к работе";
            }).ConfigureAwait(false);

            return LoginOutcome.Success();
        }
        catch (OperationCanceledException)
        {
            await Vault.ClearActiveIpatoolSlotAsync().ConfigureAwait(false);
            Platform.InvokeOnUI(() => StatusText = "Вход отменён");
            return LoginOutcome.Failed("Вход отменён.");
        }
        catch (Exception ex)
        {
            await Vault.ClearActiveIpatoolSlotAsync().ConfigureAwait(false);
            Platform.InvokeOnUI(() => StatusText = "Ошибка входа");
            return LoginOutcome.Failed(ex.Message);
        }
        finally
        {
            await Platform.InvokeOnUIAsync(() =>
            {
                IsBusy = false;
                CurrentOperationTitle = "";
            }).ConfigureAwait(false);
        }
    }

    public void SwitchAccount(AppleAccountProfile profile)
    {
        if (IsBusy) return;
        if (!profile.HasStoredToken)
        {
            StatusText = $"Введите пароль для {profile.Email}";
            return;
        }

        if (Vault.HasStoredSession(profile.Id))
        {
            var changed = ActiveAccountId != profile.Id;
            ActiveAccountId = profile.Id;
            if (changed) StatusText = $"Выбран аккаунт «{profile.Label}»";
        }
        else
        {
            var idx = Accounts.IndexOf(profile);
            if (idx >= 0)
            {
                var updated = profile.Clone();
                updated.HasStoredToken = false;
                Accounts[idx] = updated;
                SaveAccounts();
            }
            StatusText = $"Войдите в «{profile.Label}» заново — токен не найден в сейфе";
        }
    }

    public void RemoveAccount(AppleAccountProfile profile)
    {
        var wasActive = Vault.IsSessionActive(profile.Id);
        Vault.DeleteAccountData(profile.Id);
        if (wasActive)
        {
            _ = Vault.ClearActiveIpatoolSlotAsync();
        }

        Platform.DeleteAccountWebData(profile.Id);
        AccountLibraries.Remove(profile.Id.ToString());

        var prefix = $"{profile.Id}::";
        foreach (var k in OwnershipCache.Keys.Where(k => k.StartsWith(prefix, StringComparison.Ordinal)).ToList())
        {
            OwnershipCache.Remove(k);
        }

        var existing = Accounts.FirstOrDefault(a => a.Id == profile.Id);
        if (existing is not null) Accounts.Remove(existing);

        if (ActiveAccountId == profile.Id)
        {
            ActiveAccountId = Accounts.FirstOrDefault(a => a.HasStoredToken)?.Id ?? Accounts.FirstOrDefault()?.Id;
        }

        SaveAccounts();
        SaveAccountLibraries();
        SaveOwnershipCache();
        StatusText = $"Аккаунт «{profile.Label}» удалён";
    }
}
