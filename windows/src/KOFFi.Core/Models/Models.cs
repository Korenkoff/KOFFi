using System.Text.Json.Serialization;
using KOFFi.Core.Services;

namespace KOFFi.Core.Models;

public sealed class AppleAccountProfile
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Label { get; set; } = "";
    public string Email { get; set; } = "";
    public string Region { get; set; } = "RU";
    public bool HasStoredToken { get; set; }
    public string KeychainService { get; set; } = "ipatool-rs";
    public string KeychainAccount { get; set; } = "account";
    public DateTimeOffset LastUsed { get; set; } = DateTimeOffset.UtcNow;

    public AppleAccountProfile Clone() => new()
    {
        Id = Id,
        Label = Label,
        Email = Email,
        Region = Region,
        HasStoredToken = HasStoredToken,
        KeychainService = KeychainService,
        KeychainAccount = KeychainAccount,
        LastUsed = LastUsed
    };
}

public sealed class AccountLibraryItem
{
    [JsonIgnore]
    public string Id => string.IsNullOrEmpty(AppId) ? BundleId.ToLowerInvariant() : AppId;

    public string Name { get; set; } = "Приложение";
    public string EditionTitle { get; set; } = "App Store";
    public string AppId { get; set; } = "";
    public string BundleId { get; set; } = "";
    public string Category { get; set; } = "Покупки";
    public string? CatalogAppId { get; set; }
    public int VersionsCount { get; set; } = 1;
    public DateTimeOffset CheckedAt { get; set; } = DateTimeOffset.UtcNow;
    public string PurchaseDate { get; set; } = "";
    public string? IconUrl { get; set; }

    [JsonIgnore]
    public string Subtitle
    {
        get
        {
            var idLabel = string.IsNullOrEmpty(AppId) ? BundleId : AppId;
            var datePart = PurchaseDate.Length >= 10 ? $" • {PurchaseDate[..10]}" : "";
            return $"ID: {idLabel}{datePart}";
        }
    }
}

public enum OwnershipCheckState
{
    Unknown,
    Checking,
    Owned,
    NotOwned
}

public sealed class AppEdition
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string Title { get; set; } = "Основная версия";
    public string AppId { get; set; } = "";
    public string BundleId { get; set; } = "";
    public string Version { get; set; } = "";
    public string AddedDate { get; set; } = "";
    public bool IsAvailableInStore { get; set; }
    public long FileSizeBytes { get; set; }
    public string MinOS { get; set; } = "";

    [JsonIgnore]
    public string FormattedSize => ByteSizeFormatter.FormatFileSize(FileSizeBytes);

    [JsonIgnore]
    public string DetailSubtitle
    {
        get
        {
            var parts = new List<string> { $"ID: {(string.IsNullOrEmpty(AppId) ? BundleId : AppId)}" };
            if (!string.IsNullOrEmpty(Version)) parts.Add($"v{Version}");
            if (!string.IsNullOrEmpty(FormattedSize)) parts.Add(FormattedSize);
            if (!string.IsNullOrEmpty(MinOS)) parts.Add($"iOS {MinOS}+");
            if (!string.IsNullOrEmpty(AddedDate)) parts.Add(AddedDate);
            return string.Join(" • ", parts);
        }
    }
}

public sealed class CatalogApp
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string Name { get; set; } = "Приложение";
    public string Category { get; set; } = "Разное";
    public string? IconUrl { get; set; }
    public List<AppEdition> Editions { get; set; } = [];
    public Guid? PreferredAccountId { get; set; }
    public string? IconSymbol { get; set; }
    public string? AccentName { get; set; }
    public string SearchKeywords { get; set; } = "";

    // Legacy fallback fields from older macOS dumps
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? AppId { get; set; }

    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? BundleId { get; set; }

    [JsonIgnore]
    public AppEdition? LatestEdition => Editions.FirstOrDefault();

    [JsonIgnore]
    public bool HasAvailableEdition => Editions.Any(e => e.IsAvailableInStore);

    [JsonIgnore]
    public string LatestAddedDate => Editions
        .Select(e => e.AddedDate)
        .Where(d => !string.IsNullOrEmpty(d))
        .OrderByDescending(d => d, StringComparer.Ordinal)
        .FirstOrDefault() ?? "";

    [JsonIgnore]
    public string Subtitle
    {
        get
        {
            var parts = new List<string> { Category };
            if (Editions.Count > 1) parts.Add($"{Editions.Count} сб.");
            var size = LatestEdition?.FormattedSize;
            if (!string.IsNullOrEmpty(size)) parts.Add(size);
            return string.Join(" • ", parts);
        }
    }

    public void NormalizeLegacyFields()
    {
        if (Editions.Count == 0 && (!string.IsNullOrEmpty(AppId) || !string.IsNullOrEmpty(BundleId)))
        {
            Editions.Add(new AppEdition
            {
                Id = $"legacy_{AppId}_{BundleId}",
                Title = "Классическая версия",
                AppId = AppId ?? "",
                BundleId = BundleId ?? ""
            });
        }
        AppId = null;
        BundleId = null;
    }
}

public sealed class AppVersionItem
{
    public string VersionId { get; init; } = "";
    public string DisplayVersion { get; set; } = "";
    public string ReleaseDate { get; set; } = "";

    public string PickerLabel
    {
        get
        {
            var parts = new List<string>();
            if (!string.IsNullOrEmpty(DisplayVersion))
            {
                parts.Add($"v{DisplayVersion}");
                parts.Add($"({VersionId})");
            }
            else
            {
                parts.Add($"Сборка {VersionId}");
            }

            if (ReleaseDate.Length >= 10)
            {
                parts.Add($"• {ReleaseDate[..10]}");
            }
            else if (!string.IsNullOrEmpty(ReleaseDate))
            {
                parts.Add($"• {ReleaseDate}");
            }

            return string.Join(" ", parts);
        }
    }
}

public sealed class AppStoreSearchResult
{
    public string Id { get; init; } = "";
    public string Name { get; init; } = "";
    public string BundleId { get; init; } = "";
    public string Developer { get; init; } = "";
    public string Version { get; init; } = "";
    public string Genre { get; init; } = "Приложение";
    public string? ArtworkUrl { get; init; }

    public string Subtitle => string.IsNullOrEmpty(Version) ? Developer : $"{Developer} • v{Version}";
}

public sealed record InspectedIpaInfo(
    string Path,
    string Name,
    string BundleId,
    string Version,
    string MinOS,
    long FileSizeBytes,
    bool IsFairPlayEncrypted,
    bool IsValidIpa = true
);

public sealed class LocalIpaFile
{
    public string Path { get; set; } = "";
    public string FileName { get; set; } = "";
    public string AppName { get; set; } = "";
    public string BundleId { get; set; } = "";
    public string Version { get; set; } = "";
    public string MinOS { get; set; } = "";
    public long FileSizeBytes { get; set; }
    public DateTimeOffset ModifiedDate { get; set; }

    [JsonIgnore]
    public string Id => Path;

    [JsonIgnore]
    public string IconCacheKey => $"local_{(string.IsNullOrEmpty(BundleId) ? FileName : BundleId)}";

    [JsonIgnore]
    public string FormattedSize => ByteSizeFormatter.FormatFileSize(FileSizeBytes);

    [JsonIgnore]
    public string Subtitle
    {
        get
        {
            var ver = string.IsNullOrEmpty(Version) ? "—" : Version;
            var os = string.IsNullOrEmpty(MinOS) ? "" : $" • iOS {MinOS}+";
            return $"v{ver} • {FormattedSize}{os}";
        }
    }
}

public sealed class ConnectedDevice
{
    public string Udid { get; init; } = "";
    public string Name { get; init; } = "iPhone";
    public string ConnectionType { get; init; } = "USB";
    public string IosVersion { get; init; } = "iOS";

    public string Id => Udid;
    public string Subtitle => $"iOS {IosVersion} • {ConnectionType}";
}

public sealed class DeviceStorageInfo
{
    public long TotalBytes { get; init; }
    public long AvailableBytes { get; init; }

    public long UsedBytes => Math.Max(0, TotalBytes - AvailableBytes);

    public double UsedFraction => TotalBytes <= 0
        ? 0.0
        : Math.Clamp((double)UsedBytes / TotalBytes, 0.0, 1.0);

    public string FormattedAvailable => ByteSizeFormatter.FormatDecimal(AvailableBytes);
    public string FormattedTotal => ByteSizeFormatter.FormatDecimal(TotalBytes);
    public bool IsLowSpace => AvailableBytes < 2_000_000_000L;
}

public sealed class DeviceInstalledApp
{
    public string Name { get; init; } = "";
    public string BundleId { get; init; } = "";
    public string Version { get; init; } = "";
    public string AppId { get; set; } = "";
    public string ExternalVersionId { get; set; } = "";
    public string AppleAccountEmail { get; set; } = "";

    public string Id => BundleId;
    public string BundleAndVersion => string.IsNullOrEmpty(Version) ? BundleId : $"{BundleId} • v{Version}";
}

public sealed record DeviceAppUpdateInfo(string LatestVersion, string AppId);

public sealed class TransferReadyApp
{
    public string Name { get; init; } = "";
    public string BundleId { get; init; } = "";
    public string IpaPath { get; init; } = "";
    public string SourceDeviceName { get; init; } = "";
    public DateTimeOffset ExportedAt { get; init; } = DateTimeOffset.UtcNow;

    public string Id => IpaPath;
}

public enum InstallMode
{
    AppStoreRestore,
    FreeAppleID,
    CertificateP12,
    PaidDeveloper
}

public static class InstallModeExtensions
{
    public static string GetTitle(this InstallMode mode) => mode switch
    {
        InstallMode.AppStoreRestore => "Из App Store",
        InstallMode.FreeAppleID => "На 7 дней (бесплатно)",
        InstallMode.CertificateP12 => "Свой сертификат",
        InstallMode.PaidDeveloper => "Разработчик (1 год)",
        _ => mode.ToString()
    };

    public static string GetSubtitle(this InstallMode mode) => mode switch
    {
        InstallMode.AppStoreRestore => "Оригинальный файл. Не слетает.",
        InstallMode.FreeAppleID => "Обычный Apple Account. До 3 приложений.",
        InstallMode.CertificateP12 => "Файлы .p12 и .mobileprovision.",
        InstallMode.PaidDeveloper => "Платный аккаунт Apple Developer.",
        _ => ""
    };
}

public sealed class SignedAppRecord
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string AppName { get; set; } = "";
    public string IpaPath { get; set; } = "";
    public string AccountEmail { get; set; } = "";
    public bool IsPaidDev { get; set; }
    public DateTimeOffset SignedAt { get; set; } = DateTimeOffset.UtcNow;
    public DateTimeOffset ExpiresAt { get; set; } = DateTimeOffset.UtcNow;

    [JsonIgnore]
    public bool IsExpired => (ExpiresAt - DateTimeOffset.UtcNow).TotalSeconds <= 0;

    [JsonIgnore]
    public int DaysLeft
    {
        get
        {
            var remaining = (ExpiresAt - DateTimeOffset.UtcNow).TotalSeconds;
            return remaining <= 0 ? 0 : (int)Math.Ceiling(remaining / 86_400.0);
        }
    }

    [JsonIgnore]
    public bool IsExpiringSoon => !IsPaidDev && (ExpiresAt - DateTimeOffset.UtcNow).TotalSeconds <= 2 * 86_400.0;

    [JsonIgnore]
    public string ExpirationStatusText
    {
        get
        {
            var remaining = (ExpiresAt - DateTimeOffset.UtcNow).TotalSeconds;
            if (remaining <= 0) return "Истекла";
            if (remaining < 86_400.0)
            {
                int hours = Math.Max(1, (int)Math.Ceiling(remaining / 3_600.0));
                return $"Осталось {hours} ч.";
            }
            int days = (int)Math.Ceiling(remaining / 86_400.0);
            return $"Осталось {days} дн.";
        }
    }

    [JsonIgnore]
    public string StatusSubtitle => $"{AccountEmail} • {ExpirationStatusText}";

    [JsonIgnore]
    public string DurationBadge => IsPaidDev ? "1 год" : "7 дней";

    [JsonIgnore]
    public bool FileExists => !string.IsNullOrEmpty(IpaPath) && File.Exists(IpaPath);
}

public sealed record PendingResignRequest(
    Guid Id,
    string IpaPath,
    string AccountEmail,
    bool IsPaidDev
)
{
    public PendingResignRequest(string ipaPath, string accountEmail, bool isPaidDev)
        : this(Guid.NewGuid(), ipaPath, accountEmail, isPaidDev) { }
}

public sealed record QueuedOperationSummary(Guid Id, string Title, string Subtitle);

public enum StoreFilterOption
{
    All,
    InAppStore,
    OwnedInLibrary
}

public enum StoreSortOption
{
    DefaultOrder,
    NameAsc,
    AvailableFirst,
    NewestFirst
}

public static class StoreSortOptionExtensions
{
    public static string GetTitle(this StoreSortOption sort) => sort switch
    {
        StoreSortOption.DefaultOrder => "По умолчанию",
        StoreSortOption.NameAsc => "По названию (А–Я)",
        StoreSortOption.AvailableFirst => "Сначала в App Store",
        StoreSortOption.NewestFirst => "Сначала свежие",
        _ => sort.ToString()
    };

    public static string GetShortTitle(this StoreSortOption sort) => sort switch
    {
        StoreSortOption.DefaultOrder => "Сортировка",
        StoreSortOption.NameAsc => "А–Я",
        StoreSortOption.AvailableFirst => "В App Store",
        StoreSortOption.NewestFirst => "Свежие",
        _ => "Сортировка"
    };
}

public enum LibrarySortOption
{
    Newest,
    Largest,
    Name
}

public sealed class AppSettingsStore
{
    public string AnisetteServerURL { get; set; } = "https://new.ani.sidestore.io";
    public bool InstallAfterDownload { get; set; } = true;
    public DateTimeOffset? LastCatalogSync { get; set; }
    public Guid? ActiveAccountId { get; set; }
    public string? CustomIpatoolPath { get; set; }
    public string? CustomZsignPath { get; set; }
    public string? CustomPymobiledevice3Path { get; set; }
    public string? CustomSideloadCLIPath { get; set; }
    public string? CustomDownloadsDir { get; set; }
    public string? AcceptedInstallPath { get; set; }
}

public sealed class DumpAccountEntry
{
    public Guid Id { get; set; }
    public string Label { get; set; } = "";
    public string Email { get; set; } = "";
    public string Region { get; set; } = "RU";
}

public sealed class DumpSignedRecord
{
    public string AppName { get; set; } = "";
    public string AccountEmail { get; set; } = "";
    public bool IsPaidDev { get; set; }
    public DateTimeOffset SignedAt { get; set; }
    public DateTimeOffset ExpiresAt { get; set; }
}

public sealed class KoffiConfigDump
{
    public int SchemaVersion { get; set; } = 2;
    public string AppName { get; set; } = "KOFFi";
    public DateTimeOffset ExportedAt { get; set; } = DateTimeOffset.UtcNow;
    public string SecurityNote { get; set; } = "Безопасный дамп KOFFi: пароли, токены авторизации и сертификаты (.p12 / .mobileprovision) не сохраняются.";
    public AppSettingsStore Settings { get; set; } = new();
    public List<DumpAccountEntry> Accounts { get; set; } = [];
    public List<CatalogApp> Catalog { get; set; } = [];
    public List<DumpSignedRecord> SignedHistory { get; set; } = [];
}

public enum SidebarTab
{
    Store,
    Library,
    InstallFile,
    MyDevice,
    Accounts,
    Settings
}

public enum LoginOutcomeKind
{
    Success,
    NeedsTwoFactor,
    Failed
}

public sealed record LoginOutcome(LoginOutcomeKind Kind, string? ErrorMessage = null)
{
    public static LoginOutcome Success() => new(LoginOutcomeKind.Success);
    public static LoginOutcome NeedsTwoFactor() => new(LoginOutcomeKind.NeedsTwoFactor);
    public static LoginOutcome Failed(string message) => new(LoginOutcomeKind.Failed, message);
}
