using System.Text.Json;
using KOFFi.Core.Models;
using KOFFi.Core.Services;

namespace KOFFi.Core.State;

public sealed partial class AppState
{
    internal void StartDeviceMonitor()
    {
        Platform.StartUsbMonitor(() =>
        {
            if (!IsBusy)
            {
                _ = RefreshDevicesAsync(silent: true);
            }
        });

        FallbackPollCts?.Cancel();
        var cts = new CancellationTokenSource();
        FallbackPollCts = cts;

        _ = Task.Run(async () =>
        {
            await RefreshDevicesAsync(silent: true).ConfigureAwait(false);
            while (!cts.IsCancellationRequested)
            {
                try
                {
                    await Task.Delay(TimeSpan.FromSeconds(30), cts.Token).ConfigureAwait(false);
                    if (!cts.IsCancellationRequested && Platform.IsApplicationActive() && !IsBusy)
                    {
                        await RefreshDevicesAsync(silent: true).ConfigureAwait(false);
                    }
                }
                catch (OperationCanceledException)
                {
                    break;
                }
            }
        });
    }

    /// <summary>
    /// Resiliently extracts a JSON object from CLI stdout even when preceded by noisy log lines
    /// containing braces/brackets (e.g. "[INFO] debug {init}" or Python warnings).
    /// </summary>
    public static JsonDocument? ExtractJsonObject(string raw)
        => ExtractResilientJson(raw, '{', '}', JsonValueKind.Object);

    /// <summary>
    /// Resiliently extracts a JSON array from CLI stdout even when preceded by noisy log lines
    /// containing brackets (e.g. "2026-12-19 [WARNING] DeprecationWarning in [pymobiledevice3]").
    /// </summary>
    public static JsonDocument? ExtractJsonArray(string raw)
        => ExtractResilientJson(raw, '[', ']', JsonValueKind.Array);

    private static JsonDocument? ExtractResilientJson(string raw, char openChar, char closeChar, JsonValueKind expectedKind)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        int end = raw.LastIndexOf(closeChar);
        if (end < 0) return null;

        // 1. Fast path: try direct parse if already trimmed JSON
        var trimmed = raw.AsSpan().Trim();
        if (trimmed.Length >= 2 && trimmed[0] == openChar && trimmed[^1] == closeChar)
        {
            try
            {
                var doc = JsonDocument.Parse(raw);
                if (doc.RootElement.ValueKind == expectedKind) return doc;
                doc.Dispose();
            }
            catch { }
        }

        // 2. Line-anchored scan: prefer lines starting (after optional whitespace) with '{' or '['
        int lineStart = 0;
        while (lineStart <= end)
        {
            int pos = lineStart;
            while (pos <= end && (raw[pos] == ' ' || raw[pos] == '\t')) pos++;
            if (pos <= end && raw[pos] == openChar)
            {
                try
                {
                    var doc = JsonDocument.Parse(raw[pos..(end + 1)]);
                    if (doc.RootElement.ValueKind == expectedKind) return doc;
                    doc.Dispose();
                }
                catch { }
            }

            int nl = raw.IndexOf('\n', lineStart);
            if (nl < 0) break;
            lineStart = nl + 1;
        }

        // 3. Fallback: scan candidate openChar occurrences (up to 32 attempts)
        int searchFrom = 0;
        int attempts = 0;
        while (searchFrom <= end && attempts < 32)
        {
            int idx = raw.IndexOf(openChar, searchFrom);
            if (idx < 0 || idx > end) break;
            attempts++;
            try
            {
                var doc = JsonDocument.Parse(raw[idx..(end + 1)]);
                if (doc.RootElement.ValueKind == expectedKind) return doc;
                doc.Dispose();
            }
            catch { }
            searchFrom = idx + 1;
        }

        return null;
    }

    public void SelectDevice(string udid)
    {
        if (!CatalogParser.IsValidDeviceUdid(udid)) return;
        if (SelectedDeviceUdid == udid) return;
        SelectedDeviceUdid = udid;
        DeviceStorage = null;
        DeviceApps.Clear();
        InvalidateDeviceUpdatesIndex();
        DetailsAttemptedForUdid = null;
        _ = LoadDeviceDetailsAsync();
    }

    public async Task RefreshDevicesAsync(bool silent = false)
    {
        if (string.IsNullOrEmpty(Pymobiledevice3Path)) return;
        if (Interlocked.CompareExchange(ref IsRefreshingDevicesFlag, 1, 0) != 0) return;
        try
        {
            var res = await ShellEngine.Shared.RunAsync(Pymobiledevice3Path, ["usbmux", "list"], timeout: TimeSpan.FromSeconds(10))
                .ConfigureAwait(false);

            using var doc = ExtractJsonArray(res.Stdout);
            if (doc is null || doc.RootElement.ValueKind != JsonValueKind.Array)
            {
                await Platform.InvokeOnUIAsync(() =>
                {
                    if (Devices.Count > 0)
                    {
                        Devices.Clear();
                        SelectedDeviceUdid = null;
                        DeviceStorage = null;
                        DeviceApps.Clear();
                        InvalidateDeviceUpdatesIndex();
                        DetailsAttemptedForUdid = null;
                        DevicesChanged?.Invoke();
                    }
                }).ConfigureAwait(false);
                return;
            }

            // Deduplicate by UDID: prefer USB over Wi-Fi
            var byUdid = new Dictionary<string, ConnectedDevice>(StringComparer.Ordinal);
            var order = new List<string>();
            foreach (var item in doc.RootElement.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                var udid = GetJsonStr(item, "UniqueDeviceID", "Identifier").Trim();
                if (!CatalogParser.IsValidDeviceUdid(udid)) continue;

                var name = GetJsonStr(item, "DeviceName", "ProductType");
                if (string.IsNullOrEmpty(name)) name = "iPhone";
                var conn = GetJsonStr(item, "ConnectionType");
                if (string.IsNullOrEmpty(conn)) conn = "USB";
                var ver = GetJsonStr(item, "ProductVersion");
                if (string.IsNullOrEmpty(ver)) ver = "iOS";

                var dev = new ConnectedDevice { Udid = udid, Name = name, ConnectionType = conn, IosVersion = ver };
                if (byUdid.TryGetValue(udid, out var existing))
                {
                    if (!string.Equals(existing.ConnectionType, "usb", StringComparison.OrdinalIgnoreCase) &&
                        string.Equals(conn, "usb", StringComparison.OrdinalIgnoreCase))
                    {
                        byUdid[udid] = dev;
                    }
                }
                else
                {
                    byUdid[udid] = dev;
                    order.Add(udid);
                }
            }

            var found = order.Select(u => byUdid[u]).ToList();
            bool shouldLoadDetails = await Platform.InvokeOnUIAsync(() =>
            {
                Devices.Clear();
                foreach (var d in found) Devices.Add(d);

                if (SelectedDeviceUdid is null || !found.Any(d => d.Udid == SelectedDeviceUdid))
                {
                    SelectedDeviceUdid = found.FirstOrDefault()?.Udid;
                }

                bool needLoad = false;
                if (SelectedDeviceUdid is not null)
                {
                    if (DetailsAttemptedForUdid != SelectedDeviceUdid || (DeviceApps.Count == 0 && DeviceStorage is null))
                    {
                        needLoad = true;
                    }
                }
                else
                {
                    DeviceStorage = null;
                    DeviceApps.Clear();
                    InvalidateDeviceUpdatesIndex();
                    DetailsAttemptedForUdid = null;
                }

                OnPropertyChanged(nameof(SelectedDevice));
                DevicesChanged?.Invoke();
                return needLoad;
            }).ConfigureAwait(false);

            if (shouldLoadDetails)
            {
                await LoadDeviceDetailsAsync().ConfigureAwait(false);
            }
        }
        catch (Exception ex)
        {
            if (!silent) Log($"Ошибка поиска устройств: {ex.Message}");
        }
        finally
        {
            Volatile.Write(ref IsRefreshingDevicesFlag, 0);
        }
    }

    public async Task LoadDeviceDetailsAsync()
    {
        if (Interlocked.CompareExchange(ref IsLoadingDeviceInfoFlag, 1, 0) != 0) return;
        var udid = SelectedDeviceUdid;
        if (string.IsNullOrEmpty(Pymobiledevice3Path) || !CatalogParser.IsValidDeviceUdid(udid))
        {
            Volatile.Write(ref IsLoadingDeviceInfoFlag, 0);
            await Platform.InvokeOnUIAsync(() =>
            {
                DeviceStorage = null;
                DeviceApps.Clear();
                InvalidateDeviceUpdatesIndex();
            }).ConfigureAwait(false);
            return;
        }
        var validUdid = udid!;

        await Platform.InvokeOnUIAsync(() => IsLoadingDeviceInfo = true).ConfigureAwait(false);
        try
        {
            DeviceStorageInfo? loadedStorage = null;
            try
            {
                var diskRes = await ShellEngine.Shared.RunAsync(
                    Pymobiledevice3Path,
                    ["lockdown", "info", "--udid", validUdid, "-d", "com.apple.disk_usage"],
                    timeout: TimeSpan.FromSeconds(15)).ConfigureAwait(false);

                using var diskDoc = ExtractJsonObject(diskRes.Stdout);
                if (diskDoc is not null && diskDoc.RootElement.ValueKind == JsonValueKind.Object)
                {
                    var total = GetJsonLong(diskDoc.RootElement, "TotalDiskCapacity", "TotalDataCapacity");
                    var avail = GetJsonLong(diskDoc.RootElement, "TotalDataAvailable", "AmountDataAvailable");
                    if (total > 0)
                    {
                        loadedStorage = new DeviceStorageInfo { TotalBytes = total, AvailableBytes = avail };
                    }
                }
            }
            catch { }

            if (SelectedDeviceUdid != udid) return;
            if (loadedStorage is not null)
            {
                Platform.InvokeOnUI(() => DeviceStorage = loadedStorage);
            }

            CommandResult? appsRes = null;
            try
            {
                appsRes = await ShellEngine.Shared.RunAsync(
                    Pymobiledevice3Path,
                    ["apps", "list", "--udid", validUdid, "--type", "User"],
                    timeout: TimeSpan.FromSeconds(25)).ConfigureAwait(false);
            }
            catch { }

            if (appsRes is null || appsRes.ExitCode != 0)
            {
                try
                {
                    appsRes = await ShellEngine.Shared.RunAsync(
                        Pymobiledevice3Path,
                        ["apps", "list", "--udid", validUdid],
                        timeout: TimeSpan.FromSeconds(25)).ConfigureAwait(false);
                }
                catch { }
            }

            if (SelectedDeviceUdid != validUdid) return;

            var parsed = new List<DeviceInstalledApp>();
            if (appsRes is not null)
            {
                using var appsDoc = ExtractJsonObject(appsRes.Stdout);
                if (appsDoc is not null && appsDoc.RootElement.ValueKind == JsonValueKind.Object)
                {
                    foreach (var prop in appsDoc.RootElement.EnumerateObject())
                    {
                        if (prop.Value.ValueKind != JsonValueKind.Object) continue;
                        var info = prop.Value;
                        var appType = GetJsonStr(info, "ApplicationType");
                        if (string.Equals(appType, "system", StringComparison.OrdinalIgnoreCase)) continue;

                        var bundleId = prop.Name;
                        var name = GetJsonStr(info, "CFBundleDisplayName", "CFBundleName");
                        if (string.IsNullOrEmpty(name)) name = bundleId;
                        var ver = GetJsonStr(info, "CFBundleShortVersionString");

                        var appId = "";
                        var extVerId = "";
                        var appleEmail = "";

                        if (info.TryGetProperty("iTunesMetadata", out var meta) && meta.ValueKind == JsonValueKind.Object)
                        {
                            var itemId = GetJsonLong(meta, "itemId");
                            if (itemId > 0) appId = itemId.ToString();
                            var extId = GetJsonLong(meta, "softwareVersionExternalIdentifier");
                            if (extId > 0) extVerId = extId.ToString();
                            appleEmail = GetJsonStr(meta, "appleId");
                        }

                        if (string.IsNullOrEmpty(appId))
                        {
                            appId = FindCatalogAppId(bundleId);
                        }

                        parsed.Add(new DeviceInstalledApp
                        {
                            Name = name,
                            BundleId = bundleId,
                            Version = ver,
                            AppId = appId,
                            ExternalVersionId = extVerId,
                            AppleAccountEmail = appleEmail
                        });
                    }
                }
            }

            parsed.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.CurrentCultureIgnoreCase));

            await Platform.InvokeOnUIAsync(() =>
            {
                if (SelectedDeviceUdid != validUdid) return;
                DeviceApps.Clear();
                foreach (var a in parsed) DeviceApps.Add(a);
                InvalidateDeviceUpdatesIndex();
                if (DeviceStorage is not null || DeviceApps.Count > 0)
                {
                    DetailsAttemptedForUdid = validUdid;
                }
                DevicesChanged?.Invoke();
            }).ConfigureAwait(false);
        }
        finally
        {
            Volatile.Write(ref IsLoadingDeviceInfoFlag, 0);
            await Platform.InvokeOnUIAsync(() => IsLoadingDeviceInfo = false).ConfigureAwait(false);
        }
    }

    public void UninstallDeviceApp(DeviceInstalledApp devApp)
    {
        if (string.IsNullOrEmpty(Pymobiledevice3Path) || !CatalogParser.IsValidDeviceUdid(SelectedDeviceUdid))
        {
            StatusText = "Подключите iPhone кабелем к ПК";
            return;
        }
        if (!CatalogParser.IsValidBundleId(devApp.BundleId))
        {
            StatusText = "Некорректный Bundle ID приложения";
            return;
        }

        var udid = SelectedDeviceUdid!;
        var targetName = SelectedDevice?.Name ?? "iPhone";
        EnqueueOperation($"Удаление «{devApp.Name}»", targetName, async ct =>
        {
            Platform.InvokeOnUI(() => StatusText = $"Удаляем «{devApp.Name}» с {targetName}...");
            try
            {
                var res = await ShellEngine.Shared.RunAsync(
                    Pymobiledevice3Path,
                    ["apps", "uninstall", "--udid", udid, "--", devApp.BundleId],
                    timeout: TimeSpan.FromSeconds(45),
                    onLine: Log,
                    cancellationToken: ct).ConfigureAwait(false);

                if (res.ExitCode == 0)
                {
                    Platform.InvokeOnUI(() =>
                    {
                        var existing = DeviceApps.FirstOrDefault(a => a.BundleId == devApp.BundleId);
                        if (existing is not null) DeviceApps.Remove(existing);
                        InvalidateDeviceUpdatesIndex();
                        StatusText = $"«{devApp.Name}» удалено с {targetName}";
                    });
                    await LoadDeviceDetailsAsync().ConfigureAwait(false);
                }
                else
                {
                    var hint = ErrorDiagnostics.ExplainInstallError(res.Stdout + "\n" + res.Stderr, targetName);
                    Platform.InvokeOnUI(() => StatusText = hint);
                }
            }
            catch (OperationCanceledException)
            {
                Platform.InvokeOnUI(() => StatusText = $"Удаление «{devApp.Name}» отменено");
            }
            catch (Exception ex)
            {
                Platform.InvokeOnUI(() => StatusText = $"Не удалось удалить «{devApp.Name}»: {ex.Message}");
            }
        });
    }

    public void ExportDeviceAppAndTransfer(
        DeviceInstalledApp devApp,
        string? targetDeviceUdid,
        bool useExactInstalledVersion = false)
    {
        var sourceName = SelectedDevice?.Name ?? "iPhone";
        var versionHint = (useExactInstalledVersion && !string.IsNullOrEmpty(devApp.ExternalVersionId))
            ? $"v{devApp.Version}"
            : "последняя";

        EnqueueOperation($"Выгрузка «{devApp.Name}»", $"{sourceName} • {versionHint}", ct =>
            PerformExportDeviceAppAndTransferAsync(devApp, sourceName, targetDeviceUdid, useExactInstalledVersion, ct));
    }

    private async Task PerformExportDeviceAppAndTransferAsync(
        DeviceInstalledApp devApp,
        string sourceName,
        string? targetDeviceUdid,
        bool useExactInstalledVersion,
        CancellationToken ct)
    {
        if (!useExactInstalledVersion)
        {
            var (existing, upd) = await Platform.InvokeOnUIAsync(() =>
                (ExistingLocalIpa(devApp.BundleId), AvailableUpdate(devApp))).ConfigureAwait(false);
            if (existing is not null)
            {
                var localIsOutdated = upd is not null && CatalogParser.IsNewerVersion(upd.LatestVersion, existing.Version);
                if (!localIsOutdated)
                {
                    var ready = new TransferReadyApp
                    {
                        Name = devApp.Name,
                        BundleId = devApp.BundleId,
                        IpaPath = existing.Path,
                        SourceDeviceName = sourceName,
                        ExportedAt = DateTimeOffset.UtcNow
                    };
                    await Platform.InvokeOnUIAsync(() =>
                    {
                        var dup = TransferQueue.FirstOrDefault(t => t.IpaPath == ready.IpaPath);
                        if (dup is not null) TransferQueue.Remove(dup);
                        TransferQueue.Insert(0, ready);
                    }).ConfigureAwait(false);

                    if (!string.IsNullOrEmpty(targetDeviceUdid))
                    {
                        await InstallIpaInternalAsync(existing.Path, devApp.Name, targetDeviceUdid, ct).ConfigureAwait(false);
                    }
                    else
                    {
                        Platform.InvokeOnUI(() => StatusText = $"«{devApp.Name}» готов к переносу — подключите другой iPhone");
                    }
                    return;
                }
            }
        }

        if (string.IsNullOrEmpty(IpatoolPath))
        {
            Platform.InvokeOnUI(() => StatusText = "Движок скачивания не найден");
            return;
        }

        var targetAcc = await Platform.InvokeOnUIAsync(() =>
        {
            var loggedIn = Accounts.Where(a => a.HasStoredToken).ToList();
            AppleAccountProfile? matched = null;
            if (!string.IsNullOrEmpty(devApp.AppleAccountEmail))
            {
                matched = loggedIn.FirstOrDefault(a =>
                    string.Equals(a.Email, devApp.AppleAccountEmail, StringComparison.OrdinalIgnoreCase));
            }
            return (matched ?? loggedIn.FirstOrDefault(a => a.Id == ActiveAccountId))?.Clone();
        }).ConfigureAwait(false);

        if (targetAcc is null)
        {
            Platform.InvokeOnUI(() => StatusText = $"Выберите активный Apple Account, чтобы выгрузить «{devApp.Name}»");
            return;
        }

        var extVer = useExactInstalledVersion ? devApp.ExternalVersionId : "";
        Platform.InvokeOnUI(() => StatusText = $"Выгружаем «{devApp.Name}» через «{targetAcc.Label}»...");

        DownloadAttemptResult dlRes;
        try
        {
            dlRes = await Vault.WithActiveSessionAsync(targetAcc, IpatoolPath, env =>
                AttemptDownloadAsync(devApp.AppId, devApp.BundleId, extVer, targetAcc.Region, false, env, ct), ct)
                .ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            Platform.InvokeOnUI(() => StatusText = $"Выгрузка «{devApp.Name}» отменена");
            return;
        }
        catch
        {
            Platform.InvokeOnUI(() => StatusText = $"Не удалось активировать аккаунт «{targetAcc.Label}»");
            return;
        }

        if (dlRes.Kind != DownloadAttemptKind.Success || string.IsNullOrEmpty(dlRes.FilePath))
        {
            Platform.InvokeOnUI(() => StatusText = dlRes.Kind switch
            {
                DownloadAttemptKind.Cancelled => $"Выгрузка «{devApp.Name}» отменена",
                DownloadAttemptKind.NotOwned => $"«{devApp.Name}» не найдено на «{targetAcc.Label}» — переключитесь на {(string.IsNullOrEmpty(devApp.AppleAccountEmail) ? "другой аккаунт" : devApp.AppleAccountEmail)}",
                DownloadAttemptKind.AuthExpired => $"Сессия «{targetAcc.Label}» истекла — войдите в аккаунт заново",
                _ => $"Не удалось выгрузить «{devApp.Name}»: {dlRes.Error}"
            });
            return;
        }

        var exportedPath = dlRes.FilePath;
        Platform.InvokeOnUI(() =>
            RecordOwnedInLibrary(targetAcc, devApp.Name, "С iPhone", devApp.AppId, devApp.BundleId, "С iPhone", null, 1));

        await Icons.ExtractAndCacheIconFromIpaAsync(exportedPath, $"dev_{devApp.BundleId}").ConfigureAwait(false);
        await ScanLocalLibraryAsync().ConfigureAwait(false);

        var readyItem = new TransferReadyApp
        {
            Name = devApp.Name,
            BundleId = devApp.BundleId,
            IpaPath = exportedPath,
            SourceDeviceName = sourceName,
            ExportedAt = DateTimeOffset.UtcNow
        };
        Platform.InvokeOnUI(() =>
        {
            var dup = TransferQueue.FirstOrDefault(t => t.IpaPath == readyItem.IpaPath);
            if (dup is not null) TransferQueue.Remove(dup);
            TransferQueue.Insert(0, readyItem);
        });

        if (!string.IsNullOrEmpty(targetDeviceUdid))
        {
            await InstallIpaInternalAsync(exportedPath, devApp.Name, targetDeviceUdid, ct).ConfigureAwait(false);
        }
        else
        {
            Platform.InvokeOnUI(() => StatusText = $"«{devApp.Name}» выгружено! Подключите второй iPhone и нажмите «Установить»");
        }
    }

    private static string GetJsonStr(JsonElement obj, params string[] keys)
    {
        foreach (var k in keys)
        {
            if (obj.TryGetProperty(k, out var p) && p.ValueKind == JsonValueKind.String && p.GetString() is { Length: > 0 } s)
                return s;
        }
        return "";
    }

    private static long GetJsonLong(JsonElement obj, params string[] keys)
    {
        foreach (var k in keys)
        {
            if (obj.TryGetProperty(k, out var p) && p.ValueKind == JsonValueKind.Number && p.TryGetInt64(out var n))
                return n;
        }
        return 0;
    }
}
