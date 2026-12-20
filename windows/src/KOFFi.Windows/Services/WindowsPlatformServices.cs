using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Threading;
using KOFFi.Core.Models;
using KOFFi.Core.Services;
using KOFFi.Core.State;
using Microsoft.Win32;

namespace KOFFi.Windows.Services;

public sealed class WindowsPlatformServices : IPlatformServices
{
    private readonly Dispatcher _dispatcher;
    private readonly string _appDataDir;
    private readonly string _defaultDownloadsDir;
    private readonly WindowsNotificationService _notifications;

    public WindowsUsbMonitor UsbMonitor { get; } = new();

    public WindowsPlatformServices(Dispatcher dispatcher)
    {
        _dispatcher = dispatcher;
        _appDataDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "KOFFi");
        Directory.CreateDirectory(_appDataDir);

        var downloadsRoot = GetKnownDownloadsFolder()
            ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        _defaultDownloadsDir = Path.Combine(downloadsRoot, "KOFFi");
        Directory.CreateDirectory(_defaultDownloadsDir);

        _notifications = new WindowsNotificationService(_appDataDir);
    }

    public void InvokeOnUI(Action action)
    {
        if (_dispatcher.CheckAccess())
            action();
        else
            _dispatcher.BeginInvoke(action);
    }

    public Task InvokeOnUIAsync(Action action)
    {
        if (_dispatcher.CheckAccess())
        {
            action();
            return Task.CompletedTask;
        }
        return _dispatcher.InvokeAsync(action).Task;
    }

    public Task<T> InvokeOnUIAsync<T>(Func<T> func)
    {
        if (_dispatcher.CheckAccess())
        {
            return Task.FromResult(func());
        }
        return _dispatcher.InvokeAsync(func).Task;
    }

    public static string GetWindowsDisplayName()
    {
        var v = Environment.OSVersion.Version;
        var osName = (v.Major > 10 || (v.Major == 10 && v.Build >= 22000))
            ? "Windows 11"
            : $"Windows {v.Major}";
        var arch = RuntimeInformation.OSArchitecture switch
        {
            Architecture.Arm64 => "ARM64",
            Architecture.X64 => "x64",
            Architecture.X86 => "x86",
            _ => RuntimeInformation.OSArchitecture.ToString()
        };
        return $"{osName} ({arch})";
    }

    public bool IsApplicationActive()
    {
        if (_dispatcher.CheckAccess())
            return Application.Current?.Windows.OfType<Window>().Any(w => w.IsActive) ?? false;

        try
        {
            return _dispatcher.Invoke(() => Application.Current?.Windows.OfType<Window>().Any(w => w.IsActive) ?? false);
        }
        catch
        {
            return false;
        }
    }

    public string GetMachineIdentifier()
    {
        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Cryptography");
            if (key?.GetValue("MachineGuid") is string guid && !string.IsNullOrWhiteSpace(guid))
            {
                return guid.Trim();
            }
        }
        catch { }
        return $"koffi-win-{Environment.MachineName}-{Environment.UserName}";
    }

    public string GetAppDataDirectory() => _appDataDir;
    public string GetDefaultDownloadsDirectory() => _defaultDownloadsDir;
    public string GetAppBaseDirectory() => AppContext.BaseDirectory;

    public bool MoveToTrash(string path)
    {
        if (!File.Exists(path) && !Directory.Exists(path)) return false;

        try
        {
            var op = new ShFileOpStruct
            {
                wFunc = FoDelete,
                pFrom = path + "\0\0",
                fFlags = FofAllowUndo | FofNoConfirmation | FofSilent | FofNoErrorUi
            };
            int res = SHFileOperation(ref op);
            if (res == 0 && !op.fAnyOperationsAborted)
                return true;
        }
        catch { }

        // Fallback direct delete if Recycle Bin is unavailable on this drive
        try
        {
            if (File.Exists(path)) { File.Delete(path); return true; }
        }
        catch { }
        return false;
    }

    public void OpenFolder(string path)
    {
        try
        {
            var safe = AppState.SanitizeLocalPath(path);
            if (string.IsNullOrEmpty(safe)) return;
            var full = Path.GetFullPath(safe);
            Directory.CreateDirectory(full);

            var psi = new ProcessStartInfo
            {
                FileName = GetSystemExplorerPath(),
                UseShellExecute = false
            };
            psi.ArgumentList.Add(full);
            Process.Start(psi);
        }
        catch { }
    }

    public void RevealFileInExplorer(string filePath)
    {
        try
        {
            var safe = AppState.SanitizeLocalPath(filePath);
            if (string.IsNullOrEmpty(safe)) return;
            var full = Path.GetFullPath(safe);

            if (File.Exists(full) || Directory.Exists(full))
            {
                IntPtr pidl = IntPtr.Zero;
                try
                {
                    if (SHParseDisplayName(full, IntPtr.Zero, out pidl, 0, out _) == 0 && pidl != IntPtr.Zero)
                    {
                        if (SHOpenFolderAndSelectItems(pidl, 0, null, 0) == 0)
                            return;
                    }
                }
                finally
                {
                    if (pidl != IntPtr.Zero) Marshal.FreeCoTaskMem(pidl);
                }
            }

            var parent = Path.GetDirectoryName(full);
            if (!string.IsNullOrEmpty(parent) && Directory.Exists(parent))
            {
                OpenFolder(parent);
            }
        }
        catch { }
    }

    private static string GetSystemExplorerPath()
    {
        var winDir = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        if (!string.IsNullOrEmpty(winDir))
        {
            var candidate = Path.Combine(winDir, "explorer.exe");
            if (File.Exists(candidate)) return candidate;
        }
        return "explorer.exe";
    }

    public string GetWebViewProfileDir(Guid accountId)
    {
        return Path.Combine(_appDataDir, "WebProfiles", accountId.ToString("N"));
    }

    public void DeleteAccountWebData(Guid accountId)
    {
        var dir = GetWebViewProfileDir(accountId);
        Task.Run(() =>
        {
            try
            {
                if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true);
            }
            catch { }
        });
    }

    public void SyncExpiringSignatureNotifications(IReadOnlyList<SignedAppRecord> records)
    {
        _notifications.SyncExpiringSignatureNotifications(records);
    }

    public void StartUsbMonitor(Action onDeviceChanged) => UsbMonitor.Start(onDeviceChanged);
    public void StopUsbMonitor() => UsbMonitor.Stop();
    public bool IsAppleMobileDeviceServiceReady() => WindowsAppleDriverCheck.IsAppleUsbDriverInstalled();

    private static string? GetKnownDownloadsFolder()
    {
        try
        {
            Guid downloadsGuid = new("374DE290-123F-4565-9164-39C4925E467B");
            if (SHGetKnownFolderPath(ref downloadsGuid, 0, IntPtr.Zero, out IntPtr pPath) == 0 && pPath != IntPtr.Zero)
            {
                try { return Marshal.PtrToStringUni(pPath); }
                finally { Marshal.FreeCoTaskMem(pPath); }
            }
        }
        catch { }
        return null;
    }

    private const uint FoDelete = 0x0003;
    private const ushort FofSilent = 0x0004;
    private const ushort FofNoConfirmation = 0x0010;
    private const ushort FofAllowUndo = 0x0040;
    private const ushort FofNoErrorUi = 0x0400;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ShFileOpStruct
    {
        public IntPtr hwnd;
        public uint wFunc;
        [MarshalAs(UnmanagedType.LPWStr)]
        public string pFrom;
        [MarshalAs(UnmanagedType.LPWStr)]
        public string? pTo;
        public ushort fFlags;
        [MarshalAs(UnmanagedType.Bool)]
        public bool fAnyOperationsAborted;
        public IntPtr hNameMappings;
        [MarshalAs(UnmanagedType.LPWStr)]
        public string? lpszProgressTitle;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SHFileOperation(ref ShFileOpStruct fileOp);

    [DllImport("shell32.dll")]
    private static extern int SHGetKnownFolderPath(ref Guid rfid, uint dwFlags, IntPtr hToken, out IntPtr ppszPath);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SHParseDisplayName(
        [MarshalAs(UnmanagedType.LPWStr)] string pszName,
        IntPtr pbc,
        out IntPtr ppidl,
        uint sfgaoIn,
        out uint psfgaoOut);

    [DllImport("shell32.dll")]
    private static extern int SHOpenFolderAndSelectItems(
        IntPtr pidlFolder,
        uint cidl,
        IntPtr[]? apidl,
        uint dwFlags);
}
