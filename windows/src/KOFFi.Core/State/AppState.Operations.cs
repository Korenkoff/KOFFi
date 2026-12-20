using System.Globalization;
using System.Text.RegularExpressions;
using KOFFi.Core.Models;
using KOFFi.Core.Services;

namespace KOFFi.Core.State;

public sealed partial class AppState
{
    // MARK: - FIFO operation queue & cooperative cancellation

    internal void EnqueueOperation(string title, string subtitle, Func<CancellationToken, Task> run)
    {
        Platform.InvokeOnUI(() =>
        {
            var item = new QueuedWorkItem(Guid.NewGuid(), title, subtitle, run);
            PendingWorkQueue.Enqueue(item);
            SyncQueueSummaries();

            if (IsProcessingOperationQueue)
            {
                BatchTotalCount++;
                Log($"Добавлено в очередь: {title} (в ожидании: {PendingWorkQueue.Count})");
            }
            else
            {
                BatchCompletedCount = 0;
                BatchTotalCount = PendingWorkQueue.Count;
                StartOperationQueueProcessor();
            }
        });
    }

    private void SyncQueueSummaries()
    {
        QueuedOperations.Clear();
        foreach (var item in PendingWorkQueue)
        {
            QueuedOperations.Add(new QueuedOperationSummary(item.Id, item.Title, item.Subtitle));
        }
    }

    private void StartOperationQueueProcessor()
    {
        if (IsProcessingOperationQueue) return;
        IsProcessingOperationQueue = true;
        IsBusy = true;

        _ = Task.Run(async () =>
        {
            try
            {
                while (true)
                {
                    var next = await Platform.InvokeOnUIAsync(() =>
                    {
                        if (PendingWorkQueue.Count == 0)
                        {
                            IsProcessingOperationQueue = false;
                            IsBusy = false;
                            CurrentOperationTitle = "";
                            ProgressValue = null;
                            ProgressDetail = "";
                            BatchCompletedCount = 0;
                            BatchTotalCount = 0;
                            CanCancelCurrentOperation = false;
                            return (QueuedWorkItem?)null;
                        }
                        var item = PendingWorkQueue.Dequeue();
                        SyncQueueSummaries();
                        CurrentOperationTitle = item.Title;
                        ProgressValue = null;
                        ProgressDetail = "";
                        return item;
                    }).ConfigureAwait(false);

                    if (next is null) break;

                    using var opCts = new CancellationTokenSource();
                    await Platform.InvokeOnUIAsync(() =>
                    {
                        CurrentOperationCts = opCts;
                        CanCancelCurrentOperation = true;
                    }).ConfigureAwait(false);

                    try
                    {
                        await next.Run(opCts.Token).ConfigureAwait(false);
                    }
                    catch (OperationCanceledException)
                    {
                        // Handled inside operation or silently skipped
                    }
                    catch (Exception ex)
                    {
                        Log($"Ошибка операции «{next.Title}»: {ex.Message}");
                    }
                    finally
                    {
                        await Platform.InvokeOnUIAsync(() =>
                        {
                            CurrentOperationCts = null;
                            CanCancelCurrentOperation = false;
                            BatchCompletedCount++;
                        }).ConfigureAwait(false);
                    }
                }
            }
            finally
            {
                await Platform.InvokeOnUIAsync(() =>
                {
                    if (IsProcessingOperationQueue)
                    {
                        IsProcessingOperationQueue = false;
                        IsBusy = false;
                        CurrentOperationTitle = "";
                        ProgressValue = null;
                        ProgressDetail = "";
                        BatchCompletedCount = 0;
                        BatchTotalCount = 0;
                        CanCancelCurrentOperation = false;
                    }
                    if (PendingWorkQueue.Count > 0)
                    {
                        BatchCompletedCount = 0;
                        BatchTotalCount = PendingWorkQueue.Count;
                        StartOperationQueueProcessor();
                    }
                }).ConfigureAwait(false);
            }
        });
    }

    public void CancelCurrentOperation()
    {
        if (CurrentOperationCts is null) return;
        StatusText = "Отменяем операцию...";
        try { CurrentOperationCts.Cancel(); } catch { }
    }

    public void CancelQueuedOperation(Guid id)
    {
        var remaining = PendingWorkQueue.Where(x => x.Id != id).ToList();
        PendingWorkQueue.Clear();
        foreach (var r in remaining) PendingWorkQueue.Enqueue(r);
        SyncQueueSummaries();
        int running = CurrentOperationCts is not null ? 1 : 0;
        BatchTotalCount = BatchCompletedCount + PendingWorkQueue.Count + running;
    }

    public void ClearQueuedOperations()
    {
        int dropped = PendingWorkQueue.Count;
        PendingWorkQueue.Clear();
        SyncQueueSummaries();
        if (dropped > 0)
        {
            int running = CurrentOperationCts is not null ? 1 : 0;
            BatchTotalCount = BatchCompletedCount + running;
            Log($"Очередь очищена (отменено задач: {dropped})");
        }
    }

    // MARK: - Live progress parsing

    internal void ParseDownloadProgressLine(string line)
    {
        var pctMatch = DownloadPctRegex().Match(line);
        double? pct = null;
        if (pctMatch.Success &&
            double.TryParse(pctMatch.Groups[1].Value, NumberStyles.Float, CultureInfo.InvariantCulture, out var rawPct))
        {
            pct = Math.Clamp(rawPct / 100.0, 0.0, 1.0);
        }

        var spdMatch = SpeedRegex().Match(line);
        string? speed = spdMatch.Success ? spdMatch.Value : null;

        if (pct.HasValue || speed is not null)
        {
            Platform.InvokeOnUI(() =>
            {
                if (pct.HasValue) ProgressValue = pct.Value;
                if (speed is not null) ProgressDetail = speed;
            });
        }
    }

    internal void ParseInstallProgressLine(string line)
    {
        var lower = line.ToLowerInvariant();
        double? pct = null;
        string? detail = null;

        var pctMatch = InstallPctRegex().Match(line);
        if (pctMatch.Success &&
            double.TryParse(pctMatch.Groups[1].Value, NumberStyles.Float, CultureInfo.InvariantCulture, out var rawPct))
        {
            pct = Math.Clamp(rawPct / 100.0, 0.0, 1.0);
        }

        if (lower.Contains("copying") || lower.Contains("uploading")) { detail = "Копируем на iPhone"; pct ??= 0.2; }
        else if (lower.Contains("creatingstagingdirectory")) { detail = "Подготовка"; pct = Math.Max(pct ?? 0, 0.35); }
        else if (lower.Contains("extractingpackage")) { detail = "Распаковываем"; pct = Math.Max(pct ?? 0, 0.50); }
        else if (lower.Contains("inspectingpackage")) { detail = "Проверяем пакет"; pct = Math.Max(pct ?? 0, 0.62); }
        else if (lower.Contains("verifyingapplication") || lower.Contains("preflightingapplication")) { detail = "Проверяем подпись"; pct = Math.Max(pct ?? 0, 0.74); }
        else if (lower.Contains("installingapplication") || lower.Contains("creatingcontainer")) { detail = "Устанавливаем"; pct = Math.Max(pct ?? 0, 0.86); }
        else if (lower.Contains("postflightingapplication") || lower.Contains("generatingapplicationmap")) { detail = "Завершаем"; pct = Math.Max(pct ?? 0, 0.95); }
        else if (lower.Contains("complete")) { detail = "Готово"; pct = 1.0; }

        if (pct.HasValue || detail is not null)
        {
            Platform.InvokeOnUI(() =>
            {
                if (pct.HasValue) ProgressValue = Math.Max(ProgressValue ?? 0, pct.Value);
                if (detail is not null) ProgressDetail = detail;
            });
        }
    }

    // MARK: - Download & install

    internal static string SanitizeFilenamePart(string raw) => SafeFilenameRegex().Replace(raw, "_");

    internal enum DownloadAttemptKind { Success, Cancelled, NotOwned, AuthExpired, Failed }
    internal sealed record DownloadAttemptResult(DownloadAttemptKind Kind, string? FilePath = null, string? Error = null);

    public void SmartDownloadApp(CatalogApp app, AppleAccountProfile account, bool installAfter)
    {
        if (string.IsNullOrEmpty(IpatoolPath)) { StatusText = "Движок скачивания не найден"; return; }
        if (!account.HasStoredToken) { StatusText = $"Войдите в аккаунт {account.Email}"; return; }
        if (app.Editions.Count == 0) { StatusText = "У приложения нет App ID"; return; }

        var edition = app.Editions.FirstOrDefault(e => GetOwnershipState(account.Id, e) == OwnershipCheckState.Owned)
                      ?? app.Editions.FirstOrDefault(e => e.IsAvailableInStore)
                      ?? app.Editions[0];

        EnqueueOperation(app.Name, $"{edition.Title} • {account.Label}", ct =>
            PerformSmartDownloadAppAsync(app, edition, account, installAfter, ct));
    }

    private async Task PerformSmartDownloadAppAsync(
        CatalogApp app,
        AppEdition edition,
        AppleAccountProfile account,
        bool installAfter,
        CancellationToken ct)
    {
        Platform.InvokeOnUI(() => StatusText = $"Скачиваем «{app.Name}» ({edition.Title})...");

        DownloadAttemptResult dlRes;
        try
        {
            dlRes = await Vault.WithActiveSessionAsync(account, IpatoolPath, env =>
                AttemptDownloadAsync(edition.AppId, edition.BundleId, "", account.Region, edition.IsAvailableInStore, env, ct), ct)
                .ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            Platform.InvokeOnUI(() => StatusText = $"Скачивание «{app.Name}» отменено");
            return;
        }
        catch
        {
            Platform.InvokeOnUI(() => StatusText = $"Ошибка активации аккаунта «{account.Label}»");
            return;
        }

        switch (dlRes.Kind)
        {
            case DownloadAttemptKind.Success when !string.IsNullOrEmpty(dlRes.FilePath):
                Platform.InvokeOnUI(() =>
                    RecordOwnedInLibrary(account, app.Name, edition.Title, edition.AppId, edition.BundleId, app.Category, app.Id, 1));
                await Icons.ExtractAndCacheIconFromIpaAsync(dlRes.FilePath, app.Id).ConfigureAwait(false);
                await ScanLocalLibraryAsync().ConfigureAwait(false);
                Platform.InvokeOnUI(() =>
                {
                    ProgressValue = null;
                    ProgressDetail = "";
                    StatusText = $"«{app.Name}» скачано ({edition.Title})";
                });
                if (installAfter)
                {
                    if (!string.IsNullOrEmpty(SelectedDeviceUdid))
                    {
                        await InstallIpaInternalAsync(dlRes.FilePath, app.Name, SelectedDeviceUdid, ct).ConfigureAwait(false);
                    }
                    else
                    {
                        Platform.InvokeOnUI(() => StatusText = "Сохранено в «Скачанные» (iPhone не подключён)");
                    }
                }
                break;

            case DownloadAttemptKind.Cancelled:
                Platform.InvokeOnUI(() => StatusText = $"Скачивание «{app.Name}» отменено");
                break;

            case DownloadAttemptKind.NotOwned:
                Platform.InvokeOnUI(() =>
                {
                    var key = OwnershipKey(account.Id, edition.AppId, edition.BundleId);
                    OwnershipCache[key] = false;
                    SaveOwnershipCache();
                    StatusText = app.Editions.Count > 1
                        ? $"Сборка «{edition.Title}» не найдена на «{account.Label}» — откройте карточку и выберите нужный клон"
                        : $"«{app.Name}» не найдено в покупках «{account.Label}»";
                });
                break;

            case DownloadAttemptKind.AuthExpired:
                Platform.InvokeOnUI(() => StatusText = $"Сессия «{account.Label}» истекла — войдите в аккаунт заново");
                break;

            default:
                Platform.InvokeOnUI(() => StatusText = $"Ошибка скачивания «{app.Name}»: {dlRes.Error}");
                break;
        }
    }

    public void DownloadFromAppStore(
        string displayName,
        string? cacheIconKey,
        string appId,
        string bundleId,
        string externalVersionId,
        AppleAccountProfile account,
        bool installAfter)
    {
        if (string.IsNullOrEmpty(IpatoolPath)) { StatusText = "Движок скачивания не найден"; return; }
        if (!account.HasStoredToken) { StatusText = $"Сначала войдите в аккаунт {account.Email}"; return; }

        var title = !string.IsNullOrEmpty(displayName) ? displayName : (!string.IsNullOrEmpty(bundleId) ? bundleId : appId);
        EnqueueOperation(title, account.Label, ct =>
            PerformDownloadFromAppStoreAsync(title, cacheIconKey, appId, bundleId, externalVersionId, account, installAfter, ct));
    }

    private async Task PerformDownloadFromAppStoreAsync(
        string title,
        string? cacheIconKey,
        string appId,
        string bundleId,
        string externalVersionId,
        AppleAccountProfile account,
        bool installAfter,
        CancellationToken ct)
    {
        try
        {
            Platform.InvokeOnUI(() => StatusText = $"Скачиваем «{title}»...");
            var dlRes = await Vault.WithActiveSessionAsync(account, IpatoolPath, env =>
                AttemptDownloadAsync(appId, bundleId, externalVersionId, account.Region, string.IsNullOrEmpty(externalVersionId), env, ct), ct)
                .ConfigureAwait(false);

            if (dlRes.Kind != DownloadAttemptKind.Success || string.IsNullOrEmpty(dlRes.FilePath))
            {
                Platform.InvokeOnUI(() =>
                {
                    if (dlRes.Kind == DownloadAttemptKind.NotOwned)
                    {
                        var key = OwnershipKey(account.Id, appId, bundleId);
                        OwnershipCache[key] = false;
                        SaveOwnershipCache();
                    }
                    StatusText = dlRes.Kind switch
                    {
                        DownloadAttemptKind.Cancelled => $"Скачивание «{title}» отменено",
                        DownloadAttemptKind.NotOwned => $"Не найдено в покупках «{account.Label}» — попробуйте другой аккаунт",
                        DownloadAttemptKind.AuthExpired => $"Сессия «{account.Label}» истекла — войдите в аккаунт заново",
                        _ => $"Ошибка скачивания «{title}»: {dlRes.Error}"
                    };
                });
                return;
            }

            Platform.InvokeOnUI(() =>
                RecordOwnedInLibrary(account, title, "App Store", appId, bundleId, "Покупки", cacheIconKey, 1));

            if (!string.IsNullOrEmpty(cacheIconKey))
            {
                await Icons.ExtractAndCacheIconFromIpaAsync(dlRes.FilePath, cacheIconKey).ConfigureAwait(false);
            }
            await ScanLocalLibraryAsync().ConfigureAwait(false);

            Platform.InvokeOnUI(() =>
            {
                ProgressValue = null;
                ProgressDetail = "";
                StatusText = $"«{title}» скачано";
            });

            if (installAfter)
            {
                if (!string.IsNullOrEmpty(SelectedDeviceUdid))
                {
                    await InstallIpaInternalAsync(dlRes.FilePath, title, SelectedDeviceUdid, ct).ConfigureAwait(false);
                }
                else
                {
                    Platform.InvokeOnUI(() => StatusText = $"«{title}» сохранено в «Скачанные» (iPhone не подключён)");
                }
            }
        }
        catch (OperationCanceledException)
        {
            Platform.InvokeOnUI(() => StatusText = $"Скачивание «{title}» отменено");
        }
        catch
        {
            Platform.InvokeOnUI(() => StatusText = $"Ошибка скачивания «{title}»");
        }
    }

    internal async Task<DownloadAttemptResult> AttemptDownloadAsync(
        string appId,
        string bundleId,
        string externalVersionId,
        string region,
        bool tryAutoPurchase,
        IDictionary<string, string> envExtra,
        CancellationToken ct)
    {
        var cleanAppId = appId.Trim();
        var cleanBundle = bundleId.Trim();
        var rawTag = !string.IsNullOrEmpty(cleanBundle) ? cleanBundle : $"app_{cleanAppId}";
        var safeTag = SanitizeFilenamePart(rawTag);
        var safeRegion = SanitizeFilenamePart(region);
        var cleanVer = externalVersionId.Trim();
        var verSuffix = string.IsNullOrEmpty(cleanVer) ? "" : $"_v{SanitizeFilenamePart(cleanVer)}";

        var finalName = $"{safeTag}_{safeRegion}{verSuffix}.ipa";
        Directory.CreateDirectory(DownloadsDir);
        var finalPath = Path.Combine(DownloadsDir, finalName);
        var partPath = Path.Combine(DownloadsDir, $".{finalName}.part");
        TryDelete(partPath);

        var baseArgs = new List<string> { "--non-interactive", "download", "-o", partPath };
        if (CatalogParser.IsValidAppId(cleanAppId)) { baseArgs.Add("-i"); baseArgs.Add(cleanAppId); }
        else if (CatalogParser.IsValidBundleId(cleanBundle)) { baseArgs.Add("-b"); baseArgs.Add(cleanBundle); }
        else return new DownloadAttemptResult(DownloadAttemptKind.Failed, Error: "некорректный App ID или Bundle ID");

        if (!string.IsNullOrEmpty(cleanVer))
        {
            if (!CatalogParser.IsValidAppId(cleanVer))
                return new DownloadAttemptResult(DownloadAttemptKind.Failed, Error: "некорректный ID версии");
            baseArgs.Add("--version-id");
            baseArgs.Add(cleanVer);
        }

        async Task<DownloadAttemptResult> FinalizePartAsync()
        {
            if (!File.Exists(partPath) || new FileInfo(partPath).Length <= 0)
            {
                TryDelete(partPath);
                return new DownloadAttemptResult(DownloadAttemptKind.Failed, Error: "получен пустой файл");
            }
            try
            {
                await AtomicFileOperations.MoveWithRetryAsync(partPath, finalPath, ct).ConfigureAwait(false);
                return new DownloadAttemptResult(DownloadAttemptKind.Success, FilePath: finalPath);
            }
            catch
            {
                TryDelete(partPath);
                return new DownloadAttemptResult(DownloadAttemptKind.Failed, Error: "не удалось сохранить файл в папку загрузок");
            }
        }

        static DownloadAttemptResult MapFailure(CommandResult res)
        {
            var combined = res.Stdout + "\n" + res.Stderr;
            return ErrorDiagnostics.ClassifyIpatoolError(combined) switch
            {
                IpatoolErrorKind.NotOwned => new(DownloadAttemptKind.NotOwned),
                IpatoolErrorKind.AuthExpired => new(DownloadAttemptKind.AuthExpired),
                IpatoolErrorKind.Transient => new(DownloadAttemptKind.Failed, Error: "проверьте интернет или повторите позже"),
                _ => new(DownloadAttemptKind.Failed, Error: "см. журнал событий")
            };
        }

        var throttle = new StreamLineThrottle(minIntervalMs: 50);
        void OnOutput(string line)
        {
            if (!throttle.ShouldEmit(line)) return;
            Log(line);
            ParseDownloadProgressLine(line);
        }

        try
        {
            var res = await ShellEngine.Shared.RunAsync(IpatoolPath, baseArgs, envExtra: envExtra, onLine: OnOutput, cancellationToken: ct)
                .ConfigureAwait(false);
            if (res.ExitCode == 0) return await FinalizePartAsync().ConfigureAwait(false);
            TryDelete(partPath);

            var combinedLow = (res.Stdout + "\n" + res.Stderr).ToLowerInvariant();
            if (tryAutoPurchase && (combinedLow.Contains("license") || combinedLow.Contains("purchase") || combinedLow.Contains("buy")))
            {
                var purchaseArgs = new List<string>(baseArgs) { "--purchase" };
                var retry = await ShellEngine.Shared.RunAsync(IpatoolPath, purchaseArgs, envExtra: envExtra, onLine: OnOutput, cancellationToken: ct)
                    .ConfigureAwait(false);
                if (retry.ExitCode == 0) return await FinalizePartAsync().ConfigureAwait(false);
                TryDelete(partPath);
                return MapFailure(retry);
            }
            return MapFailure(res);
        }
        catch (OperationCanceledException)
        {
            TryDelete(partPath);
            return new DownloadAttemptResult(DownloadAttemptKind.Cancelled);
        }
        catch (Exception ex)
        {
            TryDelete(partPath);
            return new DownloadAttemptResult(DownloadAttemptKind.Failed, Error: ex.Message);
        }
    }

    public void InstallIpa(string path, string displayName = "", string? targetUdid = null)
    {
        if (string.IsNullOrEmpty(Pymobiledevice3Path)) { StatusText = "Движок установки не найден"; return; }
        var resolvedUdid = targetUdid ?? SelectedDeviceUdid;
        if (!CatalogParser.IsValidDeviceUdid(resolvedUdid)) { StatusText = "Подключите iPhone кабелем к ПК"; return; }

        var title = string.IsNullOrEmpty(displayName) ? Path.GetFileNameWithoutExtension(path) : displayName;
        var deviceName = Devices.FirstOrDefault(d => d.Udid == resolvedUdid)?.Name ?? "iPhone";

        EnqueueOperation($"Установка «{title}»", deviceName, ct =>
            InstallIpaInternalAsync(path, title, resolvedUdid, ct));
    }

    internal async Task InstallIpaInternalAsync(string path, string displayName, string? targetUdid, CancellationToken ct)
    {
        if (string.IsNullOrEmpty(Pymobiledevice3Path)) { Platform.InvokeOnUI(() => StatusText = "Движок установки не найден"); return; }
        if (!CatalogParser.IsValidDeviceUdid(targetUdid)) { Platform.InvokeOnUI(() => StatusText = "Подключите iPhone кабелем к ПК"); return; }
        if (string.IsNullOrWhiteSpace(path) || path.StartsWith('-') || !File.Exists(path))
        {
            Platform.InvokeOnUI(() => StatusText = "Файл .ipa не найден на диске");
            return;
        }
        var validUdid = targetUdid!;

        var targetName = await Platform.InvokeOnUIAsync(() =>
            Devices.FirstOrDefault(d => d.Udid == validUdid)?.Name ?? "iPhone").ConfigureAwait(false);
        var title = string.IsNullOrEmpty(displayName) ? Path.GetFileNameWithoutExtension(path) : displayName;

        Platform.InvokeOnUI(() =>
        {
            StatusText = $"Устанавливаем «{title}» на {targetName}...";
            ProgressValue = 0.08;
            ProgressDetail = $"Отправка на {targetName}";
        });

        var throttle = new StreamLineThrottle(minIntervalMs: 50);
        try
        {
            var res = await ShellEngine.Shared.RunAsync(
                Pymobiledevice3Path,
                ["apps", "install", "--udid", validUdid, "--", path],
                onLine: line =>
                {
                    if (!throttle.ShouldEmit(line)) return;
                    Log(line);
                    ParseInstallProgressLine(line);
                },
                cancellationToken: ct).ConfigureAwait(false);

            if (res.ExitCode == 0)
            {
                Platform.InvokeOnUI(() => StatusText = $"Готово! «{title}» установлено на {targetName}");
                if (targetUdid == SelectedDeviceUdid)
                {
                    await LoadDeviceDetailsAsync().ConfigureAwait(false);
                }
            }
            else
            {
                var hint = ErrorDiagnostics.ExplainInstallError(res.Stdout + "\n" + res.Stderr, targetName);
                Platform.InvokeOnUI(() => StatusText = hint);
            }
        }
        catch (OperationCanceledException)
        {
            Platform.InvokeOnUI(() => StatusText = $"Установка «{title}» отменена");
        }
        catch (Exception ex)
        {
            Platform.InvokeOnUI(() => StatusText = $"Ошибка установки на {targetName}: {ex.Message}");
        }
    }

    public void SignWithP12AndInstall(
        string ipaPath,
        string p12Path,
        string p12Password,
        string provisionPath,
        string customBundleId,
        string customName,
        string dylibPath,
        bool installAfter)
    {
        if (string.IsNullOrEmpty(ZsignPath)) { StatusText = "Движок подписи не найден"; return; }
        if (string.IsNullOrWhiteSpace(ipaPath) || ipaPath.StartsWith('-') || !File.Exists(ipaPath))
        {
            StatusText = "Укажите корректный файл .ipa";
            return;
        }
        if (string.IsNullOrWhiteSpace(p12Path) || p12Path.StartsWith('-') || !File.Exists(p12Path) ||
            string.IsNullOrWhiteSpace(provisionPath) || provisionPath.StartsWith('-') || !File.Exists(provisionPath))
        {
            StatusText = "Укажите существующие файлы .p12 и .mobileprovision";
            return;
        }

        var cleanBundleId = (customBundleId ?? "").Trim();
        if (!string.IsNullOrEmpty(cleanBundleId) && !CatalogParser.IsValidBundleId(cleanBundleId))
        {
            StatusText = "Некорректный формат своего Bundle ID";
            return;
        }

        var cleanCustomName = (customName ?? "").Trim();
        if (cleanCustomName.StartsWith('-'))
        {
            StatusText = "Название приложения не должно начинаться с дефиса";
            return;
        }

        var cleanDylib = (dylibPath ?? "").Trim();
        if (!string.IsNullOrEmpty(cleanDylib) && (cleanDylib.StartsWith('-') || !File.Exists(cleanDylib)))
        {
            StatusText = "Указанный файл .dylib не найден";
            return;
        }

        var baseName = SanitizeFilenamePart(Path.GetFileNameWithoutExtension(ipaPath));
        var displayTitle = string.IsNullOrEmpty(cleanCustomName) ? baseName : cleanCustomName;

        EnqueueOperation($"Подпись «{displayTitle}»", ".p12 сертификат", async ct =>
        {
            var info = await IpaInspector.InspectAsync(ipaPath, checkDrm: true, ct).ConfigureAwait(false);
            if (info.IsFairPlayEncrypted)
            {
                Platform.InvokeOnUI(() => StatusText = "Это оригинальный файл App Store — выберите режим «Из App Store»");
                return;
            }

            Directory.CreateDirectory(DownloadsDir);
            var signedPath = Path.Combine(DownloadsDir, $"{baseName}_signed.ipa");
            var partSignedPath = Path.Combine(DownloadsDir, $".{baseName}_signed.{Guid.NewGuid():N}.part.ipa");
            var tempWorkDir = Path.Combine(Path.GetTempPath(), $"koffi_zsign_{Guid.NewGuid():N}");
            Directory.CreateDirectory(tempWorkDir);

            var args = new List<string> { "-k", p12Path, "-m", provisionPath, "-t", tempWorkDir, "-o", partSignedPath };
            if (!string.IsNullOrEmpty(p12Password)) { args.Add("-p"); args.Add(p12Password); }
            if (!string.IsNullOrEmpty(cleanBundleId)) { args.Add("-b"); args.Add(cleanBundleId); }
            if (!string.IsNullOrEmpty(cleanCustomName)) { args.Add("-n"); args.Add(cleanCustomName); }
            if (!string.IsNullOrEmpty(cleanDylib)) { args.Add("-l"); args.Add(cleanDylib); }
            args.Add("--");
            args.Add(ipaPath);

            Platform.InvokeOnUI(() => StatusText = $"Подписываем «{baseName}»...");
            try
            {
                var res = await ShellEngine.Shared.RunAsync(ZsignPath, args, onLine: Log, cancellationToken: ct).ConfigureAwait(false);
                if (res.ExitCode != 0 || !File.Exists(partSignedPath) || new FileInfo(partSignedPath).Length <= 0)
                {
                    var hint = ErrorDiagnostics.ExplainZsignError(res.Stdout + "\n" + res.Stderr);
                    Platform.InvokeOnUI(() => StatusText = hint);
                    return;
                }

                await AtomicFileOperations.MoveWithRetryAsync(partSignedPath, signedPath, ct).ConfigureAwait(false);

                await ScanLocalLibraryAsync().ConfigureAwait(false);
                if (installAfter)
                {
                    if (!string.IsNullOrEmpty(SelectedDeviceUdid))
                    {
                        Platform.InvokeOnUI(() => StatusText = "Подписано! Устанавливаем на iPhone...");
                        await InstallIpaInternalAsync(signedPath, displayTitle, SelectedDeviceUdid, ct).ConfigureAwait(false);
                    }
                    else
                    {
                        Platform.InvokeOnUI(() => StatusText = "Подписано и сохранено в «Скачанные» (iPhone не подключён)");
                    }
                }
                else
                {
                    Platform.InvokeOnUI(() => StatusText = "Подписано и сохранено в «Скачанные»!");
                }
            }
            catch (OperationCanceledException)
            {
                Platform.InvokeOnUI(() => StatusText = $"Подпись «{baseName}» отменена");
            }
            catch (Exception ex)
            {
                Platform.InvokeOnUI(() => StatusText = $"Ошибка подписи: {ex.Message}");
            }
            finally
            {
                TryDelete(partSignedPath);
                try { if (Directory.Exists(tempWorkDir)) Directory.Delete(tempWorkDir, recursive: true); } catch { }
            }
        });
    }

    public void SignWithAppleId(string ipaPath, string email, string password, string authCode, bool isPaidDev)
    {
        if (string.IsNullOrEmpty(SideloadCliPath))
        {
            StatusText = "Установите emload или splice в Настройках → Для продвинутых";
            return;
        }
        if (!CatalogParser.IsValidDeviceUdid(SelectedDeviceUdid))
        {
            StatusText = "Подключите iPhone кабелем к ПК";
            return;
        }
        if (string.IsNullOrWhiteSpace(ipaPath) || ipaPath.StartsWith('-') || !File.Exists(ipaPath))
        {
            StatusText = "Укажите корректный файл .ipa";
            return;
        }

        var cleanEmail = (email ?? "").Trim();
        var cleanCode = (authCode ?? "").Trim();
        if (string.IsNullOrEmpty(cleanEmail) || cleanEmail.StartsWith('-') || !cleanEmail.Contains('@'))
        {
            StatusText = "Укажите корректный email Apple Account";
            return;
        }
        if (!string.IsNullOrEmpty(cleanCode) && (cleanCode.StartsWith('-') || !cleanCode.All(char.IsAsciiDigit)))
        {
            StatusText = "Код 2FA должен состоять только из цифр";
            return;
        }

        var udid = SelectedDeviceUdid!;
        var appName = Path.GetFileNameWithoutExtension(ipaPath);
        EnqueueOperation($"Подпись «{appName}»", isPaidDev ? "Developer (1 год)" : "7 дней", async ct =>
        {
            var info = await IpaInspector.InspectAsync(ipaPath, checkDrm: true, ct).ConfigureAwait(false);
            if (info.IsFairPlayEncrypted)
            {
                Platform.InvokeOnUI(() => StatusText = "Это оригинальный файл App Store — выберите режим «Из App Store»");
                return;
            }

            Platform.InvokeOnUI(() => StatusText = $"Подписываем «{appName}»...");
            var safeAnisette = SanitizeAnisetteUrl(AnisetteServerUrl) ?? "https://new.ani.sidestore.io";
            var env = new Dictionary<string, string> { ["ANISETTE_SERVER"] = safeAnisette };
            var args = new List<string> { "install", "--udid", udid, "--apple-id", cleanEmail, "--password", password };
            if (!string.IsNullOrEmpty(cleanCode)) { args.Add("--code"); args.Add(cleanCode); }
            args.Add("--");
            args.Add(ipaPath);

            try
            {
                var res = await ShellEngine.Shared.RunAsync(SideloadCliPath, args, envExtra: env, onLine: Log, cancellationToken: ct)
                    .ConfigureAwait(false);
                if (res.ExitCode == 0)
                {
                    int days = isPaidDev ? 365 : 7;
                    var now = DateTimeOffset.UtcNow;
                    var record = new SignedAppRecord
                    {
                        AppName = appName,
                        IpaPath = ipaPath,
                        AccountEmail = cleanEmail,
                        IsPaidDev = isPaidDev,
                        SignedAt = now,
                        ExpiresAt = now.AddDays(days)
                    };

                    Platform.InvokeOnUI(() =>
                    {
                        foreach (var old in SignedRecords.Where(r =>
                            r.AppName == appName && string.Equals(r.AccountEmail, cleanEmail, StringComparison.OrdinalIgnoreCase)).ToList())
                        {
                            SignedRecords.Remove(old);
                        }
                        SignedRecords.Insert(0, record);
                        SaveSignedRecords();
                        StatusText = $"Готово! «{appName}» установлено на {days} дн.";
                    });
                }
                else
                {
                    var combined = res.Stdout + "\n" + res.Stderr;
                    var targetName = await Platform.InvokeOnUIAsync(() =>
                        Devices.FirstOrDefault(d => d.Udid == udid)?.Name ?? "iPhone").ConfigureAwait(false);
                    var low = combined.ToLowerInvariant();
                    var msg = (low.Contains("devicelocked") || low.Contains("developermode") ||
                               low.Contains("maximumnumberofinstalledapps") || low.Contains("notenoughspace"))
                        ? ErrorDiagnostics.ExplainInstallError(combined, targetName)
                        : "Не удалось подписать — проверьте логин, пароль или код 2FA (см. журнал)";
                    Platform.InvokeOnUI(() => StatusText = msg);
                }
            }
            catch (OperationCanceledException)
            {
                Platform.InvokeOnUI(() => StatusText = $"Подпись «{appName}» отменена");
            }
            catch (Exception ex)
            {
                Platform.InvokeOnUI(() => StatusText = $"Ошибка подписи: {ex.Message}");
            }
        });
    }

    private static void TryDelete(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); } catch { }
    }

    [GeneratedRegex(@"(\d{1,3}(?:\.\d+)?)\s*%")]
    private static partial Regex DownloadPctRegex();

    [GeneratedRegex(@"\d+(?:[.,]\d+)?\s*(?:MB|MiB|KB|KiB|GB|B|МБ|КБ)/s", RegexOptions.IgnoreCase)]
    private static partial Regex SpeedRegex();

    [GeneratedRegex(@"(\d{1,3})\s*%")]
    private static partial Regex InstallPctRegex();

    [GeneratedRegex(@"[^a-zA-Z0-9._-]")]
    private static partial Regex SafeFilenameRegex();
}
