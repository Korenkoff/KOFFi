using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using KOFFi.Core.Models;
using Microsoft.Toolkit.Uwp.Notifications;
using Microsoft.Win32;

namespace KOFFi.Windows.Services;

/// <summary>
/// Schedules and displays native Windows Toast notifications for expiring 7-day signatures (48h / 18h / urgent).
/// Registers a per-user AUMID in HKCU so notifications work reliably even in unpackaged/portable mode.
/// </summary>
public sealed class WindowsNotificationService
{
    private const string AppUserModelId = "KOFFi.Windows.Desktop";
    private readonly string _stateFilePath;
    private static bool _aumidRegistered;

    public WindowsNotificationService(string appDataDir)
    {
        _stateFilePath = Path.Combine(appDataDir, "notified_signatures.json");
        EnsureAumidRegistered(appDataDir);
    }

    private static void EnsureAumidRegistered(string appDataDir)
    {
        if (_aumidRegistered) return;
        _aumidRegistered = true;
        try
        {
            _ = SetCurrentProcessExplicitAppUserModelID(AppUserModelId);
            using var key = Registry.CurrentUser.CreateSubKey($@"Software\Classes\AppUserModelId\{AppUserModelId}");
            key.SetValue("DisplayName", "KOFFi");

            var iconDiskPath = Path.Combine(appDataDir, "AppIcon.png");
            if (!File.Exists(iconDiskPath))
            {
                var res = System.Windows.Application.GetResourceStream(new Uri("pack://application:,,,/Assets/AppIcon.png"));
                if (res?.Stream is not null)
                {
                    using var src = res.Stream;
                    using var dst = File.Create(iconDiskPath);
                    src.CopyTo(dst);
                }
            }
            if (File.Exists(iconDiskPath))
            {
                key.SetValue("IconUri", iconDiskPath);
            }
        }
        catch
        {
            // Non-fatal in restricted registry environments
        }
    }

    public void SyncExpiringSignatureNotifications(IReadOnlyList<SignedAppRecord> records)
    {
        try
        {
            var now = DateTimeOffset.UtcNow;
            var freeRecords = records.Where(r => !r.IsPaidDev && r.ExpiresAt > now).ToList();
            if (freeRecords.Count == 0) return;

            var lastNotified = LoadLastNotified();
            var activeIds = new HashSet<string>(freeRecords.Select(r => r.Id.ToString()), StringComparer.Ordinal);
            foreach (var k in lastNotified.Keys.Where(k => !activeIds.Contains(k)).ToList())
            {
                lastNotified.Remove(k);
            }

            bool changed = false;
            foreach (var rec in freeRecords)
            {
                var key = rec.Id.ToString();
                var remaining = rec.ExpiresAt - now;
                var prevTs = lastNotified.GetValueOrDefault(key, 0L);
                var nowUnix = now.ToUnixTimeSeconds();

                if (remaining.TotalHours <= 18)
                {
                    if (nowUnix - prevTs >= 43_200) // at most once per 12h
                    {
                        ShowToast(
                            $"Пора обновить подпись «{rec.AppName}»",
                            $"7-дневная подпись скоро истечёт ({rec.AccountEmail}). Откройте KOFFi → Установить файл, чтобы переподписать в 1 клик.");
                        lastNotified[key] = nowUnix;
                        changed = true;
                    }
                }
                else if (remaining.TotalHours <= 48)
                {
                    if (nowUnix - prevTs >= 86_400) // at most once per 24h
                    {
                        ShowToast(
                            $"Скоро истечёт подпись «{rec.AppName}»",
                            $"До истечения 7-дневной подписи осталось меньше 2 дней ({rec.AccountEmail}). Откройте KOFFi → Установить файл для переподписи в 1 клик.");
                        lastNotified[key] = nowUnix;
                        changed = true;
                    }
                }
            }

            if (changed) SaveLastNotified(lastNotified);
        }
        catch
        {
            // Toast notifications may be unavailable in restricted/sandboxed sessions
        }
    }

    private static void ShowToast(string title, string body)
    {
        new ToastContentBuilder()
            .AddText(title)
            .AddText(body)
            .Show();
    }

    private Dictionary<string, long> LoadLastNotified()
    {
        try
        {
            if (File.Exists(_stateFilePath))
            {
                return JsonSerializer.Deserialize<Dictionary<string, long>>(File.ReadAllText(_stateFilePath))
                       ?? new Dictionary<string, long>(StringComparer.Ordinal);
            }
        }
        catch { }
        return new Dictionary<string, long>(StringComparer.Ordinal);
    }

    private void SaveLastNotified(Dictionary<string, long> data)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_stateFilePath)!);
            File.WriteAllText(_stateFilePath, JsonSerializer.Serialize(data));
        }
        catch { }
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SetCurrentProcessExplicitAppUserModelID(string appId);
}
