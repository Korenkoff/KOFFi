using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using KOFFi.Core.Models;

namespace KOFFi.Core.Services;

/// <summary>
/// Local encrypted token vault for Apple Account sessions (AES-256-GCM + HKDF-SHA256 + Windows DPAPI).
/// Strips plaintext "password" fields written by ipatool-rs immediately, enforces current-user NTFS ACLs,
/// journals temporary credential slots so even hard process termination cleans up on next launch,
/// and performs symlink-safe in-place zero-wiping on every session exit and uninstall.
/// </summary>
public sealed partial class CredentialVault
{
    private const string OrphanMarkerFileName = ".active_slot_backup.bin";

    private readonly SemaphoreSlim _slotSemaphore = new(1, 1);
    private readonly object _stateLock = new();
    private readonly string _vaultDir;
    private readonly string _sessionsRootDir;
    private readonly string _orphanMarkerPath;
    private readonly IPlatformServices _platform;
    private readonly Dictionary<string, bool> _fileStoreSupportCache = new(StringComparer.OrdinalIgnoreCase);

    private byte[]? _cachedVaultKey;
    private Guid? _activeAccountId;
    private bool _isSlotBusy;

    public CredentialVault(IPlatformServices platform)
    {
        _platform = platform;
        _vaultDir = Path.Combine(platform.GetAppDataDirectory(), "Vault");
        Directory.CreateDirectory(_vaultDir);
        TryRestrictDirectoryAclToCurrentUser(_vaultDir);

        _sessionsRootDir = Path.Combine(_vaultDir, ".sessions");
        _orphanMarkerPath = Path.Combine(_vaultDir, OrphanMarkerFileName);
    }

    private string VaultFilePath(Guid accountId) => Path.Combine(_vaultDir, $"{accountId}.vault");

    // MARK: - Credential JSON password stripping (never persist plaintext Apple password)

    /// <summary>
    /// Recursively removes any plaintext "password" or "passphrase" property at any JSON nesting depth
    /// while preserving session tokens ("password_token", DSID, storeFront, cookies, etc.).
    /// </summary>
    public static byte[] SanitizeCredentialJsonBytes(byte[] raw)
    {
        if (raw.Length == 0) return raw;
        try
        {
            using var doc = JsonDocument.Parse(raw);
            if (!ContainsSensitivePasswordKey(doc.RootElement, 0))
                return raw;

            using var ms = new MemoryStream(raw.Length);
            using (var writer = new Utf8JsonWriter(ms))
            {
                WriteSanitizedJsonElement(writer, doc.RootElement, 0);
            }
            return ms.ToArray();
        }
        catch
        {
            return raw;
        }
    }

    private static bool IsSensitivePlaintextKey(string propName) =>
        string.Equals(propName, "password", StringComparison.OrdinalIgnoreCase) ||
        string.Equals(propName, "passphrase", StringComparison.OrdinalIgnoreCase);

    private static bool ContainsSensitivePasswordKey(JsonElement el, int depth)
    {
        if (depth > 16) return false;
        if (el.ValueKind == JsonValueKind.Object)
        {
            foreach (var prop in el.EnumerateObject())
            {
                if (IsSensitivePlaintextKey(prop.Name) || ContainsSensitivePasswordKey(prop.Value, depth + 1))
                    return true;
            }
        }
        else if (el.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in el.EnumerateArray())
            {
                if (ContainsSensitivePasswordKey(item, depth + 1))
                    return true;
            }
        }
        return false;
    }

    private static void WriteSanitizedJsonElement(Utf8JsonWriter writer, JsonElement el, int depth)
    {
        if (depth > 16)
        {
            el.WriteTo(writer);
            return;
        }

        switch (el.ValueKind)
        {
            case JsonValueKind.Object:
                writer.WriteStartObject();
                foreach (var prop in el.EnumerateObject())
                {
                    if (IsSensitivePlaintextKey(prop.Name))
                        continue;
                    writer.WritePropertyName(prop.Name);
                    WriteSanitizedJsonElement(writer, prop.Value, depth + 1);
                }
                writer.WriteEndObject();
                break;

            case JsonValueKind.Array:
                writer.WriteStartArray();
                foreach (var item in el.EnumerateArray())
                {
                    WriteSanitizedJsonElement(writer, item, depth + 1);
                }
                writer.WriteEndArray();
                break;

            default:
                el.WriteTo(writer);
                break;
        }
    }

    // MARK: - AES-256-GCM + Windows DPAPI encryption bound to machine + user

    private byte[] DeriveVaultKey()
    {
        lock (_stateLock)
        {
            if (_cachedVaultKey is not null) return _cachedVaultKey;

            Directory.CreateDirectory(_vaultDir);
            TryRestrictDirectoryAclToCurrentUser(_vaultDir);

            var saltPath = Path.Combine(_vaultDir, ".salt");
            byte[] salt;
            if (File.Exists(saltPath))
            {
                var existing = File.ReadAllBytes(saltPath);
                salt = existing.Length == 32 ? existing : GenerateAndStoreSalt(saltPath);
            }
            else
            {
                salt = GenerateAndStoreSalt(saltPath);
            }

            var machineId = _platform.GetMachineIdentifier();
            var seed = Encoding.UTF8.GetBytes($"{machineId}::{Environment.UserName}::com.korenkoff.koffi.win.v2");
            var info = Encoding.UTF8.GetBytes("koffi-local-vault-aes-gcm");
            _cachedVaultKey = HKDF.DeriveKey(HashAlgorithmName.SHA256, seed, 32, salt, info);
            CryptographicOperations.ZeroMemory(seed);
            return _cachedVaultKey;
        }
    }

    private static byte[] GenerateAndStoreSalt(string saltPath)
    {
        var bytes = RandomNumberGenerator.GetBytes(32);
        WriteAtomicBytes(saltPath, bytes);
        return bytes;
    }

    public static void WriteAtomicBytes(string destPath, ReadOnlySpan<byte> data)
    {
        var dir = Path.GetDirectoryName(destPath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        var tmp = $"{destPath}.{Guid.NewGuid():N}.tmp";
        try
        {
            using (var fs = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough))
            {
                fs.Write(data);
                fs.Flush(flushToDisk: true);
            }
            AtomicFileOperations.MoveWithRetry(tmp, destPath);
        }
        catch
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            throw;
        }
    }

    private static void TryRestrictDirectoryAclToCurrentUser(string dirPath)
    {
        if (!OperatingSystem.IsWindows()) return;
        try
        {
            var currentSid = WindowsIdentity.GetCurrent().User;
            if (currentSid is null) return;

            var dirInfo = new DirectoryInfo(dirPath);
            var security = new DirectorySecurity();
            security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
            security.AddAccessRule(new FileSystemAccessRule(
                currentSid,
                FileSystemRights.FullControl,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
                PropagationFlags.None,
                AccessControlType.Allow));
            security.AddAccessRule(new FileSystemAccessRule(
                new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null),
                FileSystemRights.FullControl,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
                PropagationFlags.None,
                AccessControlType.Allow));
            dirInfo.SetAccessControl(security);
        }
        catch
        {
            // Non-fatal on filesystems without NTFS ACL support (e.g. Parallels shared Mac folders / exFAT)
        }
    }

    private void WriteToLocalVault(byte[] tokenData, Guid accountId)
    {
        var cleanToken = SanitizeCredentialJsonBytes(tokenData);
        var key = DeriveVaultKey();
        var nonce = RandomNumberGenerator.GetBytes(12);
        var cipher = new byte[cleanToken.Length];
        var tag = new byte[16];

        try
        {
            using (var aes = new AesGcm(key, 16))
            {
                aes.Encrypt(nonce, cleanToken, cipher, tag);
            }

            var combined = new byte[12 + cipher.Length + 16];
            Buffer.BlockCopy(nonce, 0, combined, 0, 12);
            Buffer.BlockCopy(cipher, 0, combined, 12, cipher.Length);
            Buffer.BlockCopy(tag, 0, combined, 12 + cipher.Length, 16);

            byte[] toPersist = OperatingSystem.IsWindows()
                ? ProtectDpapi(combined)
                : combined;

            WriteAtomicBytes(VaultFilePath(accountId), toPersist);
        }
        finally
        {
            if (!ReferenceEquals(cleanToken, tokenData))
            {
                CryptographicOperations.ZeroMemory(cleanToken);
            }
        }
    }

    private byte[]? ReadFromLocalVault(Guid accountId)
    {
        var path = VaultFilePath(accountId);
        if (!File.Exists(path)) return null;

        try
        {
            var raw = File.ReadAllBytes(path);
            if (raw.Length == 0) return null;

            byte[] combined = OperatingSystem.IsWindows()
                ? UnprotectDpapi(raw)
                : raw;

            if (combined.Length < 29) return null;

            var nonce = combined.AsSpan(0, 12);
            var cipherLen = combined.Length - 28;
            var cipher = combined.AsSpan(12, cipherLen);
            var tag = combined.AsSpan(12 + cipherLen, 16);

            var plain = new byte[cipherLen];
            var key = DeriveVaultKey();
            using (var aes = new AesGcm(key, 16))
            {
                aes.Decrypt(nonce, cipher, tag, plain);
            }

            if (plain.Length == 0) return null;

            var sanitized = SanitizeCredentialJsonBytes(plain);
            if (!ReferenceEquals(sanitized, plain))
            {
                // Auto-migrate legacy vault entry that still contained a plaintext "password" field
                CryptographicOperations.ZeroMemory(plain);
                try { WriteToLocalVault(sanitized, accountId); } catch { }
            }
            return sanitized;
        }
        catch
        {
            return null;
        }
    }

    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    private static byte[] ProtectDpapi(byte[] data)
        => ProtectedData.Protect(data, Encoding.UTF8.GetBytes("KOFFi.Vault.v2"), DataProtectionScope.CurrentUser);

    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    private static byte[] UnprotectDpapi(byte[] data)
        => ProtectedData.Unprotect(data, Encoding.UTF8.GetBytes("KOFFi.Vault.v2"), DataProtectionScope.CurrentUser);

    // MARK: - ipatool-rs file credential store & crash-safe isolated session directories

    public async Task<bool> SupportsFileCredentialStoreAsync(string ipatoolPath, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(ipatoolPath)) return false;

        lock (_stateLock)
        {
            if (_fileStoreSupportCache.TryGetValue(ipatoolPath, out var cached))
                return cached;
        }

        bool supported = true;
        try
        {
            var res = await ShellEngine.Shared.RunAsync(ipatoolPath, ["--version"], timeout: TimeSpan.FromSeconds(5), cancellationToken: ct)
                .ConfigureAwait(false);
            if (res.ExitCode == 0)
            {
                var text = res.Stdout + " " + res.Stderr;
                var m = VersionRegex().Match(text);
                if (m.Success &&
                    int.TryParse(m.Groups[1].Value, out var major) &&
                    int.TryParse(m.Groups[2].Value, out var minor))
                {
                    supported = major > 0 || minor >= 3;
                }
            }
        }
        catch
        {
            supported = true;
        }

        lock (_stateLock)
        {
            _fileStoreSupportCache[ipatoolPath] = supported;
        }
        return supported;
    }

    private static string GetRealUserIpatoolCredsPath()
    {
        var realHome = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        return Path.Combine(realHome, ".ipatool", "credentials.json");
    }

    private sealed record IsolatedSession(string SessionHome, string SessionCredsPath, string RealCredsPath, byte[]? ExternalBackup);

    private IsolatedSession CreateIsolatedSessionHome(byte[]? initialTokenData)
    {
        // Always recover/clean any orphaned slot from a prior hard crash BEFORE inspecting realCreds,
        // eliminating any startup race if an operation starts before background startup cleanup finishes.
        RecoverOrphanedGlobalCredsIfNeeded();

        var realHome = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var realIpatoolDir = Path.Combine(realHome, ".ipatool");
        Directory.CreateDirectory(Path.Combine(realIpatoolDir, "adi"));
        Directory.CreateDirectory(Path.Combine(realIpatoolDir, "cache"));

        Directory.CreateDirectory(_sessionsRootDir);
        TryRestrictDirectoryAclToCurrentUser(_sessionsRootDir);

        var sessionHome = Path.Combine(_sessionsRootDir, Guid.NewGuid().ToString("N"));
        var ipatoolDir = Path.Combine(sessionHome, ".ipatool");
        Directory.CreateDirectory(ipatoolDir);

        TryCreateDirLink(Path.Combine(ipatoolDir, "adi"), Path.Combine(realIpatoolDir, "adi"));
        TryCreateDirLink(Path.Combine(ipatoolDir, "cache"), Path.Combine(realIpatoolDir, "cache"));

        var sessionCreds = Path.Combine(ipatoolDir, "credentials.json");
        var realCreds = Path.Combine(realIpatoolDir, "credentials.json");

        // Backup any pre-existing external CLI credentials.json and journal it so crash recovery can clean/restore
        byte[]? externalBackup = null;
        try
        {
            if (File.Exists(realCreds))
            {
                externalBackup = File.ReadAllBytes(realCreds);
            }
        }
        catch { }

        PersistOrphanJournal(externalBackup);

        if (initialTokenData is not null)
        {
            var cleanData = SanitizeCredentialJsonBytes(initialTokenData);
            WriteAtomicBytes(sessionCreds, cleanData);
            WriteAtomicBytes(realCreds, cleanData);
        }
        else
        {
            SecureDeleteFile(realCreds);
        }

        return new IsolatedSession(sessionHome, sessionCreds, realCreds, externalBackup);
    }

    private void PersistOrphanJournal(byte[]? externalBackup)
    {
        try
        {
            if (externalBackup is { Length: > 0 })
            {
                byte[] payload = OperatingSystem.IsWindows() ? ProtectDpapi(externalBackup) : externalBackup;
                WriteAtomicBytes(_orphanMarkerPath, payload);
            }
            else
            {
                WriteAtomicBytes(_orphanMarkerPath, "EMPTY"u8);
            }
        }
        catch { }
    }

    private void RecoverOrphanedGlobalCredsIfNeeded()
    {
        if (!File.Exists(_orphanMarkerPath)) return;
        var realCreds = GetRealUserIpatoolCredsPath();
        try
        {
            var marker = File.ReadAllBytes(_orphanMarkerPath);
            SecureDeleteFile(realCreds);
            if (marker.Length > 0 && !marker.AsSpan().SequenceEqual("EMPTY"u8))
            {
                byte[] restored = OperatingSystem.IsWindows() ? UnprotectDpapi(marker) : marker;
                if (restored.Length > 0)
                {
                    WriteAtomicBytes(realCreds, restored);
                }
            }
        }
        catch
        {
            SecureDeleteFile(realCreds);
        }
        finally
        {
            SecureDeleteFile(_orphanMarkerPath);
        }
    }

    private void RestoreOrCleanRealCreds(string realCreds, byte[]? externalBackup)
    {
        SecureDeleteFile(realCreds);
        if (externalBackup is { Length: > 0 })
        {
            try { WriteAtomicBytes(realCreds, externalBackup); } catch { }
        }
        SecureDeleteFile(_orphanMarkerPath);
    }

    private static void TryCreateDirLink(string linkPath, string targetPath)
    {
        try
        {
            if (!Directory.Exists(linkPath))
                Directory.CreateSymbolicLink(linkPath, targetPath);
        }
        catch
        {
            try { Directory.CreateDirectory(linkPath); } catch { }
        }
    }

    /// <summary>
    /// Symlink-safe in-place zero-wipe before deletion: never traverses reparse points/symlinks,
    /// overwrites file contents in place (flushing to disk), truncates to 0 bytes, and unlinks.
    /// </summary>
    public static void SecureDeleteFile(string path)
    {
        try
        {
            if (!File.Exists(path)) return;

            var attrs = File.GetAttributes(path);
            if ((attrs & FileAttributes.ReparsePoint) != 0)
            {
                File.Delete(path);
                return;
            }

            if ((attrs & FileAttributes.ReadOnly) != 0)
            {
                File.SetAttributes(path, attrs & ~FileAttributes.ReadOnly);
            }

            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Write, FileShare.None))
            {
                long len = Math.Min(fs.Length, 1024 * 1024);
                if (len > 0)
                {
                    fs.Seek(0, SeekOrigin.Begin);
                    Span<byte> zeros = stackalloc byte[4096];
                    zeros.Clear();
                    long remaining = len;
                    while (remaining > 0)
                    {
                        int chunk = (int)Math.Min(remaining, zeros.Length);
                        fs.Write(zeros[..chunk]);
                        remaining -= chunk;
                    }
                    fs.Flush(flushToDisk: true);
                }
                fs.SetLength(0);
                fs.Flush(flushToDisk: true);
            }

            File.Delete(path);
        }
        catch
        {
            try { if (File.Exists(path)) File.Delete(path); } catch { }
        }
    }

    /// <summary>
    /// Recursively zero-wipes regular files inside a directory without traversing symlink/junction targets.
    /// Used on session teardown and during full uninstallation when user data removal is requested.
    /// </summary>
    public static void SecureWipeDirectory(string dirPath)
    {
        try
        {
            if (!Directory.Exists(dirPath)) return;
            var di = new DirectoryInfo(dirPath);
            if ((di.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                di.Delete();
                return;
            }

            foreach (var file in di.EnumerateFiles())
            {
                SecureDeleteFile(file.FullName);
            }

            foreach (var sub in di.EnumerateDirectories())
            {
                if ((sub.Attributes & FileAttributes.ReparsePoint) != 0)
                {
                    try { sub.Delete(); } catch { }
                }
                else
                {
                    SecureWipeDirectory(sub.FullName);
                }
            }

            di.Delete(recursive: true);
        }
        catch
        {
            try { if (Directory.Exists(dirPath)) Directory.Delete(dirPath, recursive: true); } catch { }
        }
    }

    private static void DestroyIsolatedSessionHome(string sessionHome) => SecureWipeDirectory(sessionHome);

    private void CleanupAllIsolatedSessionsSync()
    {
        RecoverOrphanedGlobalCredsIfNeeded();
        if (!Directory.Exists(_sessionsRootDir)) return;
        SecureWipeDirectory(_sessionsRootDir);
    }

    // MARK: - Public API

    public bool IsSessionActive(Guid accountId)
    {
        lock (_stateLock) return _activeAccountId == accountId;
    }

    public bool HasStoredSession(Guid accountId) => ReadFromLocalVault(accountId) is not null;

    public void ClearActiveIpatoolSlotSync()
    {
        CleanupAllIsolatedSessionsSync();
        lock (_stateLock)
        {
            _activeAccountId = null;
        }
    }

    public Task ClearActiveIpatoolSlotAsync() => Task.Run(ClearActiveIpatoolSlotSync);

    public async Task ClearOrphanedSlotOnStartupAsync()
    {
        bool shouldClean;
        lock (_stateLock) shouldClean = !_isSlotBusy;
        if (!shouldClean) return;

        await WithExclusiveSlotAsync(async () =>
        {
            await ClearActiveIpatoolSlotAsync().ConfigureAwait(false);
            return true;
        }).ConfigureAwait(false);
    }

    public async Task<T> WithExclusiveSlotAsync<T>(Func<Task<T>> operation, CancellationToken ct = default)
    {
        await _slotSemaphore.WaitAsync(ct).ConfigureAwait(false);
        lock (_stateLock) _isSlotBusy = true;
        try
        {
            return await operation().ConfigureAwait(false);
        }
        finally
        {
            lock (_stateLock) _isSlotBusy = false;
            _slotSemaphore.Release();
        }
    }

    public Task SaveCapturedTokenAsync(byte[] tokenData, Guid accountId)
        => Task.Run(() => WriteToLocalVault(tokenData, accountId));

    public async Task<(T Result, byte[]? TokenData)> WithFileLoginSessionAsync<T>(
        Func<Dictionary<string, string>, Task<T>> operation,
        CancellationToken ct = default)
    {
        return await WithExclusiveSlotAsync(async () =>
        {
            var session = await Task.Run(() => CreateIsolatedSessionHome(null), ct).ConfigureAwait(false);
            var env = new Dictionary<string, string>
            {
                ["IPATOOL_CREDENTIAL_STORE"] = "file",
                ["HOME"] = session.SessionHome,
                ["USERPROFILE"] = session.SessionHome
            };

            try
            {
                var result = await operation(env).ConfigureAwait(false);
                var captured = await Task.Run(() =>
                {
                    byte[]? data = null;
                    if (File.Exists(session.SessionCredsPath))
                        data = File.ReadAllBytes(session.SessionCredsPath);
                    else if (File.Exists(session.RealCredsPath))
                        data = File.ReadAllBytes(session.RealCredsPath);

                    RestoreOrCleanRealCreds(session.RealCredsPath, session.ExternalBackup);
                    DestroyIsolatedSessionHome(session.SessionHome);

                    if (data is not { Length: > 0 }) return null;
                    var clean = SanitizeCredentialJsonBytes(data);
                    if (!ReferenceEquals(clean, data)) CryptographicOperations.ZeroMemory(data);
                    return clean;
                }).ConfigureAwait(false);

                return (result, captured);
            }
            catch
            {
                await Task.Run(() =>
                {
                    RestoreOrCleanRealCreds(session.RealCredsPath, session.ExternalBackup);
                    DestroyIsolatedSessionHome(session.SessionHome);
                }).ConfigureAwait(false);
                throw;
            }
        }, ct).ConfigureAwait(false);
    }

    public async Task<T> WithActiveSessionAsync<T>(
        AppleAccountProfile profile,
        string ipatoolPath,
        Func<Dictionary<string, string>, Task<T>> operation,
        CancellationToken ct = default)
    {
        _ = await SupportsFileCredentialStoreAsync(ipatoolPath, ct).ConfigureAwait(false);

        return await WithExclusiveSlotAsync(async () =>
        {
            var (session, originalData) = await Task.Run(() =>
            {
                var tokenData = ReadFromLocalVault(profile.Id);
                if (tokenData is null || tokenData.Length == 0)
                    throw new InvalidOperationException("Токен аккаунта не найден — войдите в аккаунт заново");
                return (CreateIsolatedSessionHome(tokenData), tokenData);
            }, ct).ConfigureAwait(false);

            lock (_stateLock) _activeAccountId = profile.Id;

            var env = new Dictionary<string, string>
            {
                ["IPATOOL_CREDENTIAL_STORE"] = "file",
                ["HOME"] = session.SessionHome,
                ["USERPROFILE"] = session.SessionHome
            };

            void FinalizeSession()
            {
                try
                {
                    byte[]? updated = null;
                    if (File.Exists(session.SessionCredsPath))
                    {
                        var candidate = SanitizeCredentialJsonBytes(File.ReadAllBytes(session.SessionCredsPath));
                        if (!candidate.AsSpan().SequenceEqual(originalData)) updated = candidate;
                    }
                    if (updated is null && File.Exists(session.RealCredsPath))
                    {
                        var candidate = SanitizeCredentialJsonBytes(File.ReadAllBytes(session.RealCredsPath));
                        if (!candidate.AsSpan().SequenceEqual(originalData)) updated = candidate;
                    }

                    if (updated is { Length: > 0 } && IsValidJson(updated))
                    {
                        WriteToLocalVault(updated, profile.Id);
                    }
                }
                catch { }
                finally
                {
                    CryptographicOperations.ZeroMemory(originalData);
                    RestoreOrCleanRealCreds(session.RealCredsPath, session.ExternalBackup);
                    DestroyIsolatedSessionHome(session.SessionHome);
                    lock (_stateLock)
                    {
                        if (_activeAccountId == profile.Id) _activeAccountId = null;
                    }
                }
            }

            try
            {
                var result = await operation(env).ConfigureAwait(false);
                await Task.Run(FinalizeSession).ConfigureAwait(false);
                return result;
            }
            catch
            {
                await Task.Run(FinalizeSession).ConfigureAwait(false);
                throw;
            }
        }, ct).ConfigureAwait(false);
    }

    public void DeleteAccountData(Guid accountId)
    {
        SecureDeleteFile(VaultFilePath(accountId));
        lock (_stateLock)
        {
            if (_activeAccountId == accountId) _activeAccountId = null;
        }
    }

    private static bool IsValidJson(byte[] bytes)
    {
        try
        {
            using var _ = JsonDocument.Parse(bytes);
            return true;
        }
        catch
        {
            return false;
        }
    }

    [GeneratedRegex(@"(\d+)\.(\d+)")]
    private static partial Regex VersionRegex();
}
