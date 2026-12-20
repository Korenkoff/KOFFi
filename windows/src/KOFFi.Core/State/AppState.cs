using System.Collections.ObjectModel;
using System.Reflection;
using System.Text.Json;
using System.Text.RegularExpressions;
using CommunityToolkit.Mvvm.ComponentModel;
using KOFFi.Core.Models;
using KOFFi.Core.Services;

namespace KOFFi.Core.State;

public sealed partial class AppState : ObservableObject
{
    public static string AppVersion
    {
        get
        {
            var infoVer = Assembly.GetEntryAssembly()?.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
            if (!string.IsNullOrWhiteSpace(infoVer))
            {
                var plusIdx = infoVer.IndexOf('+');
                return plusIdx > 0 ? infoVer[..plusIdx] : infoVer;
            }
            var ver = Assembly.GetEntryAssembly()?.GetName().Version;
            if (ver is not null && ver.Major > 0)
                return $"{ver.Major}.{ver.Minor}";
            return "2.27";
        }
    }

    internal static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        WriteIndented = false
    };

    internal static readonly JsonSerializerOptions DumpJsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        WriteIndented = true
    };

    private static readonly string[] OpenCatalogUrls =
    [
        "https://raw.githubusercontent.com/krohoborapp/krohobor/main/catalog.txt",
        "https://cdn.jsdelivr.net/gh/krohoborapp/krohobor@main/catalog.txt",
        "https://fastly.jsdelivr.net/gh/krohoborapp/krohobor@main/catalog.txt"
    ];

    private static readonly string[] OpenAppsListUrls =
    [
        "https://raw.githubusercontent.com/kda2495/IPA_Downloader/main/Files/AppsList.txt",
        "https://cdn.jsdelivr.net/gh/kda2495/IPA_Downloader@main/Files/AppsList.txt",
        "https://fastly.jsdelivr.net/gh/kda2495/IPA_Downloader@main/Files/AppsList.txt"
    ];

    private static readonly string[] OpenAvailabilityUrls =
    [
        "https://raw.githubusercontent.com/krohoborapp/krohobor/data/availability.json",
        "https://cdn.jsdelivr.net/gh/krohoborapp/krohobor@data/availability.json",
        "https://fastly.jsdelivr.net/gh/krohoborapp/krohobor@data/availability.json"
    ];

    public IPlatformServices Platform { get; }
    public CredentialVault Vault { get; }
    public IconService Icons { get; }

    internal readonly string SupportDir;
    internal readonly string DefaultDownloadsDir;
    internal bool IsInitializing = true;

    internal Dictionary<string, string> CatalogSearchIndex = new(StringComparer.Ordinal);
    internal Dictionary<string, string> CatalogAppIdByBundleId = new(StringComparer.OrdinalIgnoreCase);
    internal Dictionary<string, AvailabilityMeta> AvailabilityByAppId = new(StringComparer.Ordinal);
    internal Dictionary<string, (string AppId, AvailabilityMeta Meta)> AvailabilityByBundleId = new(StringComparer.OrdinalIgnoreCase);
    internal Dictionary<string, HashSet<string>> OwnedAppIdsByAccount = new(StringComparer.Ordinal);
    internal Dictionary<string, HashSet<string>> OwnedBundleIdsByAccount = new(StringComparer.Ordinal);
    internal Dictionary<string, LocalIpaFile> LocalIpaCache = new(StringComparer.OrdinalIgnoreCase);
    internal Dictionary<string, LocalIpaFile>? CachedLocalIpaByBundleId;
    internal List<CatalogApp>? CachedDisplayedCatalog;
    internal HashSet<string>? CachedOwnedCatalogAppIds;
    internal Dictionary<string, DeviceAppUpdateInfo>? CachedDeviceUpdatesByBundleId;

    internal CancellationTokenSource? FallbackPollCts;
    internal CancellationTokenSource? StatusDismissCts;
    internal CancellationTokenSource? CurrentOperationCts;
    internal readonly Queue<QueuedWorkItem> PendingWorkQueue = new();
    internal bool IsProcessingOperationQueue;
    internal int IsRefreshingDevicesFlag;
    internal int IsLoadingDeviceInfoFlag;
    internal int IsSyncingCatalogFlag;
    internal int IsScanningLibraryFlag;
    internal bool NeedsRescanLibrary;
    internal string? DetailsAttemptedForUdid;
    internal int SearchGeneration;

    private readonly SemaphoreSlim _ioLock = new(1, 1);
    private readonly object _writeChainLock = new();
    private Task _pendingWriteChain = Task.CompletedTask;

    internal sealed record QueuedWorkItem(Guid Id, string Title, string Subtitle, Func<CancellationToken, Task> Run);

    // Collections
    public ObservableCollection<AppleAccountProfile> Accounts { get; } = [];
    public ObservableCollection<CatalogApp> Catalog { get; } = [];
    public ObservableCollection<string> Categories { get; } = ["Все"];
    public ObservableCollection<ConnectedDevice> Devices { get; } = [];
    public ObservableCollection<SignedAppRecord> SignedRecords { get; } = [];
    public ObservableCollection<LocalIpaFile> LocalIpas { get; } = [];
    public ObservableCollection<TransferReadyApp> TransferQueue { get; } = [];
    public ObservableCollection<DeviceInstalledApp> DeviceApps { get; } = [];
    public ObservableCollection<AppStoreSearchResult> SearchResults { get; } = [];
    public ObservableCollection<string> Logs { get; } = [];
    public ObservableCollection<QueuedOperationSummary> QueuedOperations { get; } = [];

    // Libraries & ownership caches
    public Dictionary<string, List<AccountLibraryItem>> AccountLibraries { get; private set; } = new(StringComparer.Ordinal);
    public Dictionary<string, bool> OwnershipCache { get; private set; } = new(StringComparer.Ordinal);
    public HashSet<string> CheckingOwnershipKeys { get; } = new(StringComparer.Ordinal);

    // Observable scalar state
    [ObservableProperty] private Guid? _activeAccountId;
    [ObservableProperty] private string? _selectedDeviceUdid;
    [ObservableProperty] private string _accountLibraryError = "";
    [ObservableProperty] private bool _isScanningLibrary;
    [ObservableProperty] private string _downloadsDir;
    [ObservableProperty] private DeviceStorageInfo? _deviceStorage;
    [ObservableProperty] private bool _isLoadingDeviceInfo;

    [ObservableProperty] private bool _isSearchingStore;
    [ObservableProperty] private bool _isSyncingCatalog;
    [ObservableProperty] private DateTimeOffset? _lastCatalogSync;
    [ObservableProperty] private string _storeSearchQuery = "";
    [ObservableProperty] private string _selectedStoreCategory = "Все";
    [ObservableProperty] private StoreFilterOption _storeFilter = StoreFilterOption.All;
    [ObservableProperty] private StoreSortOption _storeSort = StoreSortOption.DefaultOrder;

    // Tools
    [ObservableProperty] private string _ipatoolPath = "";
    [ObservableProperty] private string _zsignPath = "";
    [ObservableProperty] private string _pymobiledevice3Path = "";
    [ObservableProperty] private string _sideloadCliPath = "";

    // Navigation & signals
    [ObservableProperty] private SidebarTab _selectedTab = SidebarTab.Store;
    [ObservableProperty] private string? _pendingInstallFilePath;
    [ObservableProperty] private PendingResignRequest? _pendingResignRequest;
    [ObservableProperty] private int _openLogsSignal;
    [ObservableProperty] private int _openProToolsSignal;

    // Settings
    [ObservableProperty] private string _anisetteServerUrl = "https://new.ani.sidestore.io";
    [ObservableProperty] private bool _installAfterDownload = true;
    [ObservableProperty] private string? _customDownloadsPath;
    [ObservableProperty] private string? _acceptedInstallPath;

    // Status, progress, queue
    [ObservableProperty] private bool _isBusy;
    [ObservableProperty] private string _statusText = "Готов к работе";
    [ObservableProperty] private double? _progressValue;
    [ObservableProperty] private string _progressDetail = "";
    [ObservableProperty] private string _currentOperationTitle = "";
    [ObservableProperty] private int _batchCompletedCount;
    [ObservableProperty] private int _batchTotalCount;
    [ObservableProperty] private bool _canCancelCurrentOperation;

    // Events for Views to subscribe to
    public event Action? CatalogChanged;
    public event Action? OwnershipChanged;
    public event Action? AccountsChanged;
    public event Action? DevicesChanged;
    public event Action? LocalLibraryChanged;
    public event Action? SignedRecordsChanged;
    public event Action<AppleAccountProfile?>? LoginRequested;
    public event Action? ManualAddRequested;
    public event Action? SafetyGuideRequested;

    public string ToolsInstallCommand =>
        "powershell -ExecutionPolicy ByPass -c \"irm https://astral.sh/uv/install.ps1 | iex; uv tool install --force --managed-python --python 3.12 pymobiledevice3\"";

    public IReadOnlyList<string> MissingRequiredTools
    {
        get
        {
            var missing = new List<string>();
            if (string.IsNullOrEmpty(IpatoolPath)) missing.Add("ipatool");
            if (string.IsNullOrEmpty(Pymobiledevice3Path)) missing.Add("pymobiledevice3");
            return missing;
        }
    }

    public bool HasZsign => !string.IsNullOrEmpty(ZsignPath) && File.Exists(ZsignPath);

    public bool HasMissingRequiredTools => MissingRequiredTools.Count > 0;
    public int ExpiringSignedCount => SignedRecords.Count(r => r.IsExpiringSoon);
    public ConnectedDevice? SelectedDevice => Devices.FirstOrDefault(d => d.Udid == SelectedDeviceUdid);
    public AppleAccountProfile? ActiveAccount => Accounts.FirstOrDefault(a => a.Id == ActiveAccountId);
    public bool ShowStatusToast => IsBusy || StatusText != "Готов к работе";

    public AppState(IPlatformServices? platform = null, bool startBackgroundTasks = true)
    {
        Platform = platform ?? new HeadlessPlatformServices();
        Vault = new CredentialVault(Platform);
        Icons = new IconService(Platform);

        SupportDir = Platform.GetAppDataDirectory();
        Directory.CreateDirectory(SupportDir);

        DefaultDownloadsDir = Platform.GetDefaultDownloadsDirectory();
        Directory.CreateDirectory(DefaultDownloadsDir);
        _downloadsDir = DefaultDownloadsDir;

        LoadData();
        DetectTools(forceReset: false);
        RebuildCategories();
        RebuildAvailabilityIndices();
        RebuildAccountLibraryIndices();
        IsInitializing = false;

        Platform.SyncExpiringSignatureNotifications(SignedRecords.ToList());

        if (startBackgroundTasks)
        {
            StartDeviceMonitor();
            _ = Task.Run(async () =>
            {
                await Vault.ClearOrphanedSlotOnStartupAsync().ConfigureAwait(false);
                await ScanLocalLibraryAsync().ConfigureAwait(false);
                await SyncAllCatalogsAsync(silent: true).ConfigureAwait(false);
            });
        }
    }

    partial void OnActiveAccountIdChanged(Guid? value)
    {
        InvalidateOwnedCatalogCache();
        SaveSettings();
        OnPropertyChanged(nameof(ActiveAccount));
        AccountsChanged?.Invoke();
    }

    partial void OnStoreSearchQueryChanged(string value) => InvalidateDisplayedCatalogCache();
    partial void OnSelectedStoreCategoryChanged(string value) => InvalidateDisplayedCatalogCache();
    partial void OnStoreFilterChanged(StoreFilterOption value) => InvalidateDisplayedCatalogCache();
    partial void OnStoreSortChanged(StoreSortOption value) => InvalidateDisplayedCatalogCache();

    internal void InvalidateDisplayedCatalogCache() => CachedDisplayedCatalog = null;

    internal void InvalidateOwnedCatalogCache()
    {
        CachedOwnedCatalogAppIds = null;
        CachedDisplayedCatalog = null;
    }

    internal void InvalidateLocalIpaIndex() => CachedLocalIpaByBundleId = null;

    internal void InvalidateDeviceUpdatesIndex() => CachedDeviceUpdatesByBundleId = null;

    partial void OnSelectedDeviceUdidChanged(string? value)
    {
        OnPropertyChanged(nameof(SelectedDevice));
        DevicesChanged?.Invoke();
    }

    partial void OnIpatoolPathChanged(string value) { SaveSettings(); NotifyToolsChanged(); }
    partial void OnZsignPathChanged(string value) { SaveSettings(); NotifyToolsChanged(); }
    partial void OnPymobiledevice3PathChanged(string value) { SaveSettings(); NotifyToolsChanged(); }
    partial void OnSideloadCliPathChanged(string value) { SaveSettings(); }
    partial void OnAnisetteServerUrlChanged(string value) { SaveSettings(); }
    partial void OnInstallAfterDownloadChanged(bool value) { SaveSettings(); }
    partial void OnCustomDownloadsPathChanged(string? value) { SaveSettings(); }
    partial void OnAcceptedInstallPathChanged(string? value) { SaveSettings(); }

    partial void OnIsBusyChanged(bool value)
    {
        OnPropertyChanged(nameof(ShowStatusToast));
        ScheduleStatusAutoDismiss();
    }

    partial void OnStatusTextChanged(string value)
    {
        OnPropertyChanged(nameof(ShowStatusToast));
        ScheduleStatusAutoDismiss();
    }

    private void NotifyToolsChanged()
    {
        OnPropertyChanged(nameof(MissingRequiredTools));
        OnPropertyChanged(nameof(HasMissingRequiredTools));
        OnPropertyChanged(nameof(HasZsign));
    }

    public void Shutdown()
    {
        Platform.StopUsbMonitor();
        FallbackPollCts?.Cancel();
        StatusDismissCts?.Cancel();
        CurrentOperationCts?.Cancel();
        FlushPendingWrites();
        Vault.ClearActiveIpatoolSlotSync();
    }

    public Task FlushPendingWritesAsync()
    {
        lock (_writeChainLock)
        {
            return _pendingWriteChain;
        }
    }

    public void FlushPendingWrites(int timeoutMs = 4000)
    {
        Task pending;
        lock (_writeChainLock)
        {
            pending = _pendingWriteChain;
        }
        try
        {
            pending.Wait(timeoutMs);
        }
        catch { }
    }

    private void ScheduleStatusAutoDismiss()
    {
        StatusDismissCts?.Cancel();
        StatusDismissCts = null;
        if (IsBusy || StatusText == "Готов к работе") return;

        var snapshot = StatusText;
        var cts = new CancellationTokenSource();
        StatusDismissCts = cts;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(TimeSpan.FromSeconds(15), cts.Token).ConfigureAwait(false);
                Platform.InvokeOnUI(() =>
                {
                    if (!cts.IsCancellationRequested && !IsBusy && StatusText == snapshot)
                    {
                        StatusText = "Готов к работе";
                    }
                });
            }
            catch (OperationCanceledException) { }
        });
    }

    public void Log(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return;
        var sanitized = SanitizeLogLine(raw);
        bool isProgress = IsProgressLikeLogLine(sanitized);
        var line = $"[{DateTime.Now:HH:mm:ss}] {sanitized}";
        Platform.InvokeOnUI(() =>
        {
            if (isProgress && Logs.Count > 0 && IsProgressLikeLogLine(Logs[^1]))
            {
                Logs[^1] = line;
                return;
            }
            Logs.Add(line);
            while (Logs.Count > 250) Logs.RemoveAt(0);
        });
    }

    private static bool IsProgressLikeLogLine(string line)
    {
        // Coalesce pure download/transfer progress lines (e.g. "45.2% 12.4 MB/s") without hiding errors
        if (!line.Contains('%')) return false;
        if (line.Contains("error", StringComparison.OrdinalIgnoreCase) ||
            line.Contains("fail", StringComparison.OrdinalIgnoreCase) ||
            line.Contains("ошибк", StringComparison.OrdinalIgnoreCase))
            return false;
        return ProgressLogMarkerRegex().IsMatch(line);
    }

    public void ClearLogs()
    {
        Platform.InvokeOnUI(() => Logs.Clear());
    }

    public static string SanitizeLogLine(string raw)
    {
        if (string.IsNullOrEmpty(raw)) return raw;

        // Fast keyword pre-filter: skip 9 regex passes on 99% of ordinary log lines
        if (!raw.Contains("pass", StringComparison.OrdinalIgnoreCase) &&
            !raw.Contains("-p", StringComparison.Ordinal) &&
            !raw.Contains("code", StringComparison.OrdinalIgnoreCase) &&
            !raw.Contains("token", StringComparison.OrdinalIgnoreCase) &&
            !raw.Contains("bearer", StringComparison.OrdinalIgnoreCase) &&
            !raw.Contains("cookie", StringComparison.OrdinalIgnoreCase) &&
            !raw.Contains("x-apple", StringComparison.OrdinalIgnoreCase))
        {
            return raw;
        }

        var s = PasswordFlagRegex().Replace(raw, "$1***");
        s = ShortPasswordFlagRegex().Replace(s, "$1***");
        s = AuthCodeFlagRegex().Replace(s, "$1***");
        s = KeychainPassphraseFlagRegex().Replace(s, "$1***");
        s = JsonPasswordFieldRegex().Replace(s, "$1***$2");
        s = PasswordTokenRegex().Replace(s, "$1***");
        s = BearerTokenRegex().Replace(s, "$1***");
        s = AppleHeaderSecretRegex().Replace(s, "$1***");
        s = CookieSecretRegex().Replace(s, "$1***");
        return s;
    }

    public void DetectTools(bool forceReset = false)
    {
        if (forceReset || string.IsNullOrEmpty(IpatoolPath) || !File.Exists(IpatoolPath))
        {
            var ipatool = ShellEngine.Shared.FindBinary("ipatool");
            IpatoolPath = !string.IsNullOrEmpty(ipatool) ? ipatool : ShellEngine.Shared.FindBinary("ipatool-rs");
        }
        if (forceReset || string.IsNullOrEmpty(ZsignPath) || !File.Exists(ZsignPath))
            ZsignPath = ShellEngine.Shared.FindBinary("zsign");
        if (forceReset || string.IsNullOrEmpty(Pymobiledevice3Path) || !File.Exists(Pymobiledevice3Path))
            Pymobiledevice3Path = ShellEngine.Shared.FindBinary("pymobiledevice3");
        if (forceReset || string.IsNullOrEmpty(SideloadCliPath) || !File.Exists(SideloadCliPath))
        {
            var emload = ShellEngine.Shared.FindBinary("emload");
            var splice = ShellEngine.Shared.FindBinary("splice");
            SideloadCliPath = !string.IsNullOrEmpty(emload) ? emload : splice;
        }
        NotifyToolsChanged();
    }

    public void SetDownloadsDirectory(string dirPath)
    {
        var safeDir = SanitizeLocalPath(dirPath);
        if (string.IsNullOrEmpty(safeDir)) return;

        var full = Path.GetFullPath(safeDir);
        Directory.CreateDirectory(full);
        DownloadsDir = full;
        CustomDownloadsPath = string.Equals(full.TrimEnd('\\', '/'), DefaultDownloadsDir.TrimEnd('\\', '/'), StringComparison.OrdinalIgnoreCase)
            ? null
            : full;
        LocalIpaCache.Clear();
        StatusText = $"Папка загрузок: {Path.GetFileName(full.TrimEnd('\\', '/'))}";
        _ = ScanLocalLibraryAsync();
    }

    public void ResetDownloadsDirectory() => SetDownloadsDirectory(DefaultDownloadsDir);

    public void RequestOpenLogin(AppleAccountProfile? prefill = null) => LoginRequested?.Invoke(prefill);
    public void RequestManualAdd() => ManualAddRequested?.Invoke();
    public void RequestSafetyGuide() => SafetyGuideRequested?.Invoke();

    public void OpenIncomingIpa(string path)
    {
        if (!string.Equals(Path.GetExtension(path), ".ipa", StringComparison.OrdinalIgnoreCase)) return;
        PendingInstallFilePath = path;
        SelectedTab = SidebarTab.InstallFile;
    }

    public void RequestResign(SignedAppRecord record)
    {
        if (string.IsNullOrEmpty(record.IpaPath) || !File.Exists(record.IpaPath))
        {
            StatusText = $"Файл .ipa для «{record.AppName}» не найден на диске — выберите его вручную";
            SelectedTab = SidebarTab.InstallFile;
            return;
        }

        PendingResignRequest = new PendingResignRequest(record.IpaPath, record.AccountEmail, record.IsPaidDev);
        SelectedTab = SidebarTab.InstallFile;
        StatusText = $"Готово к переподписи «{record.AppName}» — введите пароль Apple Account";
    }

    public void OpenLogsInSettings()
    {
        SelectedTab = SidebarTab.Settings;
        OpenLogsSignal++;
    }

    public void OpenProToolsInSettings()
    {
        SelectedTab = SidebarTab.Settings;
        OpenProToolsSignal++;
    }

    public void RemoveSignedRecord(SignedAppRecord record)
    {
        SignedRecords.Remove(record);
        SaveSignedRecords();
    }

    // MARK: - Persistence

    private void LoadData()
    {
        Guid? savedActiveId = null;

#pragma warning disable MVVMTK0034 // Direct backing-field initialization during startup load without triggering SaveSettings
        var settingsPath = Path.Combine(SupportDir, "settings.json");
        if (File.Exists(settingsPath))
        {
            try
            {
                var saved = JsonSerializer.Deserialize<AppSettingsStore>(File.ReadAllText(settingsPath), JsonOptions);
                if (saved is not null)
                {
                    var cleanAnisette = SanitizeAnisetteUrl(saved.AnisetteServerURL);
                    if (cleanAnisette is not null) _anisetteServerUrl = cleanAnisette;
                    _installAfterDownload = saved.InstallAfterDownload;
                    _lastCatalogSync = saved.LastCatalogSync;
                    savedActiveId = saved.ActiveAccountId;
                    _acceptedInstallPath = SanitizeLocalPath(saved.AcceptedInstallPath);

                    if (SanitizeLocalPath(saved.CustomIpatoolPath) is { } safeIpa) _ipatoolPath = safeIpa;
                    if (SanitizeLocalPath(saved.CustomZsignPath) is { } safeZsign) _zsignPath = safeZsign;
                    if (SanitizeLocalPath(saved.CustomPymobiledevice3Path) is { } safePymd) _pymobiledevice3Path = safePymd;
                    if (SanitizeLocalPath(saved.CustomSideloadCLIPath) is { } safeSide) _sideloadCliPath = safeSide;
                    if (SanitizeLocalPath(saved.CustomDownloadsDir) is { } safeDl && Directory.Exists(safeDl))
                    {
                        _customDownloadsPath = safeDl;
                        _downloadsDir = safeDl;
                    }
                }
            }
            catch { }
        }

        var accountsPath = Path.Combine(SupportDir, "accounts.json");
        if (File.Exists(accountsPath))
        {
            try
            {
                var saved = JsonSerializer.Deserialize<List<AppleAccountProfile>>(File.ReadAllText(accountsPath), JsonOptions);
                if (saved is not null)
                {
                    foreach (var a in saved) Accounts.Add(a);
                    if (savedActiveId.HasValue && saved.Any(a => a.Id == savedActiveId.Value))
                        _activeAccountId = savedActiveId.Value;
                    else
                        _activeAccountId = saved.FirstOrDefault(a => a.HasStoredToken)?.Id ?? saved.FirstOrDefault()?.Id;
                }
            }
            catch { }
        }
#pragma warning restore MVVMTK0034

        byte[]? cachedAvailBytes = null;
        var availCachePath = Path.Combine(SupportDir, "availability_cache.json");
        if (File.Exists(availCachePath))
        {
            try
            {
                var fi = new FileInfo(availCachePath);
                if (fi.Length is > 0 and <= 50 * 1024 * 1024)
                    cachedAvailBytes = File.ReadAllBytes(availCachePath);
            }
            catch { }
        }

        var availBytes = cachedAvailBytes ?? LoadBundledFile("availability.json");
        if (availBytes is not null)
        {
            AvailabilityByAppId = CatalogParser.ParseAvailabilityJson(availBytes);
            if (AvailabilityByAppId.Count == 0 && cachedAvailBytes is not null)
            {
                var fallbackBundled = LoadBundledFile("availability.json");
                if (fallbackBundled is not null)
                    AvailabilityByAppId = CatalogParser.ParseAvailabilityJson(fallbackBundled);
            }
        }

        var defaultIds = new HashSet<string>(DefaultRuCatalog.Select(a => a.Id), StringComparer.Ordinal);
        var catalogPath = Path.Combine(SupportDir, "catalog.json");
        bool loadedCatalog = false;
        if (File.Exists(catalogPath))
        {
            try
            {
                var saved = JsonSerializer.Deserialize<List<CatalogApp>>(File.ReadAllText(catalogPath), JsonOptions);
                if (saved is { Count: > 0 } && !saved.Select(a => a.Id).All(defaultIds.Contains))
                {
                    foreach (var a in saved) a.NormalizeLegacyFields();
                    if ((!saved.Any(a => a.HasAvailableEdition) || !saved.Any(a => a.Editions.Any(e => e.FileSizeBytes > 0))) &&
                        AvailabilityByAppId.Count > 0)
                    {
                        CatalogParser.ApplyAvailabilityMeta(AvailabilityByAppId, saved);
                    }
                    foreach (var a in saved) Catalog.Add(a);
                    loadedCatalog = true;
                }
            }
            catch { }
        }

        if (!loadedCatalog)
        {
            var bundled = LoadBundledCatalog();
            var initial = bundled.Count > 0 ? bundled : DefaultRuCatalog;
            foreach (var a in initial) Catalog.Add(a);
            SaveCatalog();
        }

        LoadJsonFile("signed.json", (List<SignedAppRecord> list) =>
        {
            foreach (var r in list) SignedRecords.Add(r);
        });
        LoadJsonFile("account_libraries.json", (Dictionary<string, List<AccountLibraryItem>> dict) => AccountLibraries = dict);
        LoadJsonFile("ownership_cache.json", (Dictionary<string, bool> dict) => OwnershipCache = dict);
        LoadJsonFile("local_ipa_cache.json", (Dictionary<string, LocalIpaFile> dict) => LocalIpaCache = dict);
    }

    private void LoadJsonFile<T>(string filename, Action<T> apply)
    {
        var path = Path.Combine(SupportDir, filename);
        if (!File.Exists(path)) return;
        try
        {
            var val = JsonSerializer.Deserialize<T>(File.ReadAllText(path), JsonOptions);
            if (val is not null) apply(val);
        }
        catch { }
    }

    internal void WriteJsonAsync<T>(T value, string filename)
    {
        byte[] bytes;
        try
        {
            bytes = JsonSerializer.SerializeToUtf8Bytes(value, JsonOptions);
        }
        catch
        {
            return;
        }

        var target = Path.Combine(SupportDir, filename);
        lock (_writeChainLock)
        {
            var prev = _pendingWriteChain;
            _pendingWriteChain = Task.Run(async () =>
            {
                try { await prev.ConfigureAwait(false); } catch { }
                await _ioLock.WaitAsync().ConfigureAwait(false);
                var tmp = target + ".tmp";
                try
                {
                    Directory.CreateDirectory(SupportDir);
                    await File.WriteAllBytesAsync(tmp, bytes).ConfigureAwait(false);
                    await AtomicFileOperations.MoveWithRetryAsync(tmp, target).ConfigureAwait(false);
                }
                catch
                {
                    try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
                }
                finally
                {
                    _ioLock.Release();
                }
            });
        }
    }

    public void SaveSettings()
    {
        if (IsInitializing) return;
        var store = new AppSettingsStore
        {
            AnisetteServerURL = AnisetteServerUrl,
            InstallAfterDownload = InstallAfterDownload,
            LastCatalogSync = LastCatalogSync,
            ActiveAccountId = ActiveAccountId,
            CustomIpatoolPath = string.IsNullOrEmpty(IpatoolPath) ? null : IpatoolPath,
            CustomZsignPath = string.IsNullOrEmpty(ZsignPath) ? null : ZsignPath,
            CustomPymobiledevice3Path = string.IsNullOrEmpty(Pymobiledevice3Path) ? null : Pymobiledevice3Path,
            CustomSideloadCLIPath = string.IsNullOrEmpty(SideloadCliPath) ? null : SideloadCliPath,
            CustomDownloadsDir = CustomDownloadsPath,
            AcceptedInstallPath = AcceptedInstallPath
        };
        WriteJsonAsync(store, "settings.json");
    }

    public void SaveAccounts()
    {
        InvalidateOwnedCatalogCache();
        WriteJsonAsync(Accounts.ToList(), "accounts.json");
        OnPropertyChanged(nameof(ActiveAccount));
        AccountsChanged?.Invoke();
    }

    public void SaveCatalog()
    {
        RebuildCategories();
        InvalidateDisplayedCatalogCache();
        InvalidateOwnedCatalogCache();
        InvalidateDeviceUpdatesIndex();
        WriteJsonAsync(Catalog.ToList(), "catalog.json");
        CatalogChanged?.Invoke();
    }

    public void SaveSignedRecords()
    {
        var list = SignedRecords.ToList();
        WriteJsonAsync(list, "signed.json");
        Platform.SyncExpiringSignatureNotifications(list);
        OnPropertyChanged(nameof(ExpiringSignedCount));
        SignedRecordsChanged?.Invoke();
    }

    public void SaveAccountLibraries()
    {
        RebuildAccountLibraryIndices();
        InvalidateOwnedCatalogCache();
        WriteJsonAsync(AccountLibraries, "account_libraries.json");
        OwnershipChanged?.Invoke();
    }

    public void SaveOwnershipCache()
    {
        InvalidateOwnedCatalogCache();
        WriteJsonAsync(OwnershipCache, "ownership_cache.json");
        OwnershipChanged?.Invoke();
    }

    internal void SaveLocalIpaCache()
    {
        WriteJsonAsync(LocalIpaCache, "local_ipa_cache.json");
    }

    public static List<CatalogApp> DefaultRuCatalog =>
    [
        new() { Id = "sberbank", Name = "СберБанк Онлайн", Category = "Банки", Editions = [new() { Id = "ed_492224193", Title = "Оригинал", AppId = "492224193", BundleId = "ru.sberbank.sberbankonline" }], IconSymbol = "creditcard.fill", AccentName = "green", SearchKeywords = "сбер, sber, сбербанк" },
        new() { Id = "tbank", Name = "Т-Банк (Тинькофф)", Category = "Банки", Editions = [new() { Id = "ed_455652438", Title = "Оригинал", AppId = "455652438", BundleId = "ru.tcsbank.TinkoffBank" }], IconSymbol = "shield.fill", AccentName = "yellow", SearchKeywords = "т-банк, тинькофф, tinkoff, tbank" },
        new() { Id = "alfabank", Name = "Альфа-Банк", Category = "Банки", Editions = [new() { Id = "ed_353194635", Title = "Оригинал", AppId = "353194635", BundleId = "ru.alfabank.oapi" }], IconSymbol = "a.circle.fill", AccentName = "red", SearchKeywords = "альфа, alfa" },
        new() { Id = "vtb", Name = "ВТБ Онлайн", Category = "Банки", Editions = [new() { Id = "ed_402323254", Title = "Оригинал", AppId = "402323254", BundleId = "ru.vtb24.mobilebanking.ios" }], IconSymbol = "building.columns.fill", AccentName = "blue", SearchKeywords = "втб, vtb" },
        new() { Id = "2gis", Name = "2ГИС", Category = "Сервисы", Editions = [new() { Id = "ed_481627348", Title = "Оригинал", AppId = "481627348", BundleId = "ru.dublgis.dgismobile" }], IconSymbol = "map.fill", AccentName = "mint", SearchKeywords = "2гис, 2gis, карты" }
    ];

    [GeneratedRegex(@"(--password(?:\s+|=))(?:""(?:\\.|[^""])*""|'[^']*'|\S+)", RegexOptions.IgnoreCase)]
    private static partial Regex PasswordFlagRegex();

    [GeneratedRegex(@"((?:^|\s)-p(?:\s+|=))(?:""(?:\\.|[^""])*""|'[^']*'|\S+)")]
    private static partial Regex ShortPasswordFlagRegex();

    [GeneratedRegex(@"(--(?:auth-code|code)(?:\s+|=))(?:""(?:\\.|[^""])*""|'[^']*'|\S+)", RegexOptions.IgnoreCase)]
    private static partial Regex AuthCodeFlagRegex();

    [GeneratedRegex(@"(--keychain-passphrase(?:\s+|=))(?:""(?:\\.|[^""])*""|'[^']*'|\S+)", RegexOptions.IgnoreCase)]
    private static partial Regex KeychainPassphraseFlagRegex();

    [GeneratedRegex(@"(""password""\s*:\s*"")(?:\\.|[^""\\])*("")", RegexOptions.IgnoreCase)]
    private static partial Regex JsonPasswordFieldRegex();

    [GeneratedRegex(@"((?:passwordToken|password_token)[""']?\s*[:=]\s*[""']?)([^""'\s,}]+)", RegexOptions.IgnoreCase)]
    private static partial Regex PasswordTokenRegex();

    [GeneratedRegex(@"(Authorization\s*:\s*Bearer\s+)(\S+)", RegexOptions.IgnoreCase)]
    private static partial Regex BearerTokenRegex();

    [GeneratedRegex(@"((?:X-Apple-GS-Token|X-Apple-I-MD(?:-M)?|X-Apple-ID-Session-Id)\s*[:=]\s*[""']?)([^""'\s,;}\r\n]+)", RegexOptions.IgnoreCase)]
    private static partial Regex AppleHeaderSecretRegex();

    [GeneratedRegex(@"((?:Set-Cookie|Cookie|raw_cookie)[""']?\s*[:=]\s*[""']?)([^\r\n""'}]+)", RegexOptions.IgnoreCase)]
    private static partial Regex CookieSecretRegex();

    [GeneratedRegex(@"\b\d{1,3}(?:\.\d+)?\s*%")]
    private static partial Regex ProgressLogMarkerRegex();
}
