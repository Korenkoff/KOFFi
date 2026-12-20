using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using KOFFi.Core.Services;
using KOFFi.Core.State;
using Microsoft.Win32;

namespace KOFFi.Windows.Services;

public sealed record InstalledAppRecord(string InstallDir, string Version, bool IsInnoManaged);

/// <summary>
/// Manages native Windows installation, Start Menu / Desktop shortcuts (.lnk via IShellLinkW),
/// Control Panel / Settings "Installed Apps" registration, in-place upgrades, and clean uninstallation.
/// </summary>
public static class WindowsInstallationService
{
    public const string InnoAppIdKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\{7B2E4E4A-8D61-4F3D-9E71-9E402B7A1C12}_is1";
    public const string SelfUninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\KOFFi";
    public const string AumidKey = @"Software\Classes\AppUserModelId\KOFFi.Windows.Desktop";

    public static string DefaultInstallDir => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Programs",
        "KOFFi");

    public static bool IsInstalledViaInnoSetup()
    {
        try
        {
            using var hkcu = Registry.CurrentUser.OpenSubKey(InnoAppIdKey);
            if (hkcu is not null) return true;
            using var hklm = Registry.LocalMachine.OpenSubKey(InnoAppIdKey);
            if (hklm is not null) return true;
        }
        catch { }
        return false;
    }

    public static InstalledAppRecord? GetExistingInstalledInfo()
    {
        try
        {
            using var inno = Registry.CurrentUser.OpenSubKey(InnoAppIdKey)
                             ?? Registry.LocalMachine.OpenSubKey(InnoAppIdKey);
            if (inno is not null)
            {
                var dir = (inno.GetValue("InstallLocation") as string ?? "").Trim().TrimEnd('\\', '/');
                var ver = (inno.GetValue("DisplayVersion") as string ?? "").Trim();
                if (!string.IsNullOrEmpty(dir) && Directory.Exists(dir))
                {
                    return new InstalledAppRecord(dir, ver, IsInnoManaged: true);
                }
            }

            using var self = Registry.CurrentUser.OpenSubKey(SelfUninstallKey);
            if (self is not null)
            {
                var dir = (self.GetValue("InstallLocation") as string ?? "").Trim().TrimEnd('\\', '/');
                var ver = (self.GetValue("DisplayVersion") as string ?? "").Trim();
                if (!string.IsNullOrEmpty(dir) && Directory.Exists(dir))
                {
                    return new InstalledAppRecord(dir, ver, IsInnoManaged: false);
                }
            }
        }
        catch { }
        return null;
    }

    public static string NormalizeCustomInstallDirectory(string pickedDir)
    {
        var norm = Path.GetFullPath(pickedDir).TrimEnd('\\', '/');
        var leaf = Path.GetFileName(norm);
        if (!string.IsNullOrEmpty(leaf) && leaf.Contains("KOFFi", StringComparison.OrdinalIgnoreCase))
            return norm;

        if (File.Exists(Path.Combine(norm, "KOFFi.exe")) || File.Exists(Path.Combine(norm, "KOFFi.dll")))
            return norm;

        return Path.Combine(norm, "KOFFi");
    }

    public static string CopySelfToTargetDirectory(string targetDir, string appVersion)
    {
        var sourceDir = Path.GetFullPath(AppContext.BaseDirectory).TrimEnd('\\', '/');
        var fullTarget = Path.GetFullPath(targetDir).TrimEnd('\\', '/');
        var exeName = Path.GetFileName(Environment.ProcessPath ?? "KOFFi.exe");

        if (string.Equals(fullTarget, sourceDir, StringComparison.OrdinalIgnoreCase))
        {
            try { File.WriteAllText(Path.Combine(fullTarget, "installed_version.txt"), appVersion); } catch { }
            return Path.Combine(fullTarget, exeName);
        }

        if (fullTarget.StartsWith(sourceDir + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException("Нельзя выбрать вложенную папку внутри текущего каталога KOFFi.");
        }

        // Stop any older KOFFi instance running from targetDir before overwriting files during an upgrade
        TerminateOtherKoffiProcesses(fullTarget);

        Directory.CreateDirectory(fullTarget);

        foreach (var dirPath in Directory.GetDirectories(sourceDir, "*", SearchOption.AllDirectories))
        {
            var rel = Path.GetRelativePath(sourceDir, dirPath);
            Directory.CreateDirectory(Path.Combine(fullTarget, rel));
        }

        foreach (var filePath in Directory.GetFiles(sourceDir, "*", SearchOption.AllDirectories))
        {
            var rel = Path.GetRelativePath(sourceDir, filePath);
            var dest = Path.Combine(fullTarget, rel);
            AtomicFileOperations.CopyWithRetry(filePath, dest);
        }

        try
        {
            File.WriteAllText(Path.Combine(fullTarget, "installed_version.txt"), appVersion);
        }
        catch { }

        return Path.Combine(fullTarget, exeName);
    }

    public static void RegisterSelfInstall(string installDir, string exePath, string appVersion, bool createDesktopShortcut)
    {
        RegisterCurrentUserIpaAssociation(exePath);

        // Create Start Menu shortcut
        var startMenuFolder = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.Programs),
            "KOFFi");
        Directory.CreateDirectory(startMenuFolder);
        TryCreateShortcut(Path.Combine(startMenuFolder, "KOFFi.lnk"), exePath, installDir, "KOFFi — менеджер приложений iOS");

        if (createDesktopShortcut)
        {
            var desktop = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
            TryCreateShortcut(Path.Combine(desktop, "KOFFi.lnk"), exePath, installDir, "KOFFi — менеджер приложений iOS");
        }

        // Register in Windows Control Panel / Settings -> Installed Apps (unless Inno Setup already manages it)
        if (!IsInstalledViaInnoSetup())
        {
            try
            {
                long sizeKb = EstimateDirectorySizeKb(installDir);
                using var key = Registry.CurrentUser.CreateSubKey(SelfUninstallKey);
                key.SetValue("DisplayName", "KOFFi");
                key.SetValue("DisplayVersion", appVersion);
                key.SetValue("Publisher", "KOFFi");
                key.SetValue("DisplayIcon", $"\"{exePath}\",0");
                key.SetValue("InstallLocation", installDir);
                key.SetValue("UninstallString", $"\"{exePath}\" --uninstall");
                key.SetValue("QuietUninstallString", $"\"{exePath}\" --uninstall --silent");
                key.SetValue("InstallDate", DateTime.Now.ToString("yyyyMMdd"));
                key.SetValue("EstimatedSize", (int)Math.Clamp(sizeKb, 1024, int.MaxValue), RegistryValueKind.DWord);
                key.SetValue("NoModify", 1, RegistryValueKind.DWord);
                key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
            }
            catch { }
        }
    }

    public static void RegisterCurrentUserIpaAssociation(string exePath)
    {
        try
        {
            using (var extKey = Registry.CurrentUser.CreateSubKey(@"Software\Classes\.ipa"))
                extKey.SetValue("", "KOFFi.IPAFile");

            using (var progKey = Registry.CurrentUser.CreateSubKey(@"Software\Classes\KOFFi.IPAFile"))
                progKey.SetValue("", "iOS App Package (.ipa)");

            using (var iconKey = Registry.CurrentUser.CreateSubKey(@"Software\Classes\KOFFi.IPAFile\DefaultIcon"))
                iconKey.SetValue("", $"\"{exePath}\",0");

            using (var cmdKey = Registry.CurrentUser.CreateSubKey(@"Software\Classes\KOFFi.IPAFile\shell\open\command"))
                cmdKey.SetValue("", $"\"{exePath}\" \"%1\"");
        }
        catch
        {
            // Non-fatal if registry policy blocks HKCU classes
        }
    }

    public static async Task LaunchLocalInstallerAndShutdownAsync(App app, AppState state, string installerExePath)
    {
        if (string.IsNullOrWhiteSpace(installerExePath) || !File.Exists(installerExePath))
            throw new FileNotFoundException("Файл инсталлятора не найден.", installerExePath);

        if (!string.Equals(Path.GetExtension(installerExePath), ".exe", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Выберите исполняемый файл установщика (.exe).");

        await state.FlushPendingWritesAsync();
        app.ReleaseSingleInstanceLock();

        Process.Start(new ProcessStartInfo
        {
            FileName = installerExePath,
            WorkingDirectory = Path.GetDirectoryName(installerExePath) ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            UseShellExecute = true
        });

        app.Shutdown();
    }

    public static void PerformSelfUninstall(string installDir, string appDataDir, bool removeUserData)
    {
        var fullInstallDir = Path.GetFullPath(installDir).TrimEnd('\\', '/');

        // 1. Close any other running KOFFi instances
        TerminateOtherKoffiProcesses(null);

        // 2. Remove shortcuts
        try
        {
            var startMenuFolder = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.Programs),
                "KOFFi");
            if (Directory.Exists(startMenuFolder))
                Directory.Delete(startMenuFolder, recursive: true);
        }
        catch { }

        try
        {
            var desktopLink = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
                "KOFFi.lnk");
            if (File.Exists(desktopLink)) File.Delete(desktopLink);
        }
        catch { }

        // 3. Remove registry entries (.ipa association, AUMID, Control Panel Uninstall entry)
        try
        {
            using var extKey = Registry.CurrentUser.OpenSubKey(@"Software\Classes\.ipa", writable: true);
            if (string.Equals(extKey?.GetValue("") as string, "KOFFi.IPAFile", StringComparison.OrdinalIgnoreCase))
            {
                extKey?.DeleteValue("", throwOnMissingValue: false);
            }
        }
        catch { }

        TryDeleteRegistrySubKeyTree(@"Software\Classes\KOFFi.IPAFile");
        TryDeleteRegistrySubKeyTree(AumidKey);
        TryDeleteRegistrySubKeyTree(SelfUninstallKey);

        // 4. Optional user data cleanup (zero-wipe vault first, then delete web profiles, settings, cache)
        if (removeUserData && !string.IsNullOrWhiteSpace(appDataDir))
        {
            try
            {
                var vaultDir = Path.Combine(appDataDir, "Vault");
                if (Directory.Exists(vaultDir))
                {
                    CredentialVault.SecureWipeDirectory(vaultDir);
                }
                if (Directory.Exists(appDataDir))
                    Directory.Delete(appDataDir, recursive: true);
            }
            catch { }
        }

        // 5. Schedule delayed removal of installDir after this process exits (safety-checked so we never delete root/system folders)
        if (IsSafeInstallDirToDelete(fullInstallDir) &&
            !fullInstallDir.Contains('"') &&
            !fullInstallDir.Contains('\r') &&
            !fullInstallDir.Contains('\n'))
        {
            try
            {
                var escapedForBatch = fullInstallDir.Replace("%", "%%", StringComparison.Ordinal);
                var batchPath = Path.Combine(Path.GetTempPath(), $"koffi_uninstall_{Guid.NewGuid():N}.cmd");
                var script = new StringBuilder();
                script.AppendLine("@echo off");
                script.AppendLine("ping 127.0.0.1 -n 3 > nul");
                script.AppendLine($"rmdir /s /q \"{escapedForBatch}\"");
                script.AppendLine("del \"%~f0\"");
                File.WriteAllText(batchPath, script.ToString(), new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));

                Process.Start(new ProcessStartInfo
                {
                    FileName = "cmd.exe",
                    Arguments = $"/C \"{batchPath}\"",
                    WorkingDirectory = Path.GetTempPath(),
                    CreateNoWindow = true,
                    UseShellExecute = false
                });
            }
            catch { }
        }
    }

    public static bool IsSafeInstallDirToDelete(string fullDir)
    {
        if (string.IsNullOrWhiteSpace(fullDir)) return false;
        var norm = Path.GetFullPath(fullDir).TrimEnd('\\', '/');
        var root = (Path.GetPathRoot(norm) ?? "").TrimEnd('\\', '/');
        if (string.Equals(norm, root, StringComparison.OrdinalIgnoreCase)) return false;

        var leaf = Path.GetFileName(norm);
        if (!leaf.Contains("KOFFi", StringComparison.OrdinalIgnoreCase)) return false;

        return File.Exists(Path.Combine(norm, "KOFFi.exe")) || File.Exists(Path.Combine(norm, "KOFFi.dll"));
    }

    private static void TerminateOtherKoffiProcesses(string? onlyInsideDirectory)
    {
        int myPid = Environment.ProcessId;
        foreach (var proc in Process.GetProcessesByName("KOFFi"))
        {
            try
            {
                if (proc.Id == myPid) continue;
                if (!string.IsNullOrEmpty(onlyInsideDirectory))
                {
                    var path = proc.MainModule?.FileName;
                    if (string.IsNullOrEmpty(path) ||
                        !path.StartsWith(onlyInsideDirectory + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }
                }
                proc.CloseMainWindow();
                if (!proc.WaitForExit(2500))
                {
                    proc.Kill(entireProcessTree: true);
                    proc.WaitForExit(1500);
                }
            }
            catch { }
            finally
            {
                proc.Dispose();
            }
        }
    }

    private static long EstimateDirectorySizeKb(string dir)
    {
        try
        {
            long bytes = 0;
            foreach (var f in Directory.EnumerateFiles(dir, "*", SearchOption.AllDirectories))
            {
                try { bytes += new FileInfo(f).Length; } catch { }
            }
            return Math.Max(1, bytes / 1024);
        }
        catch
        {
            return 140_000;
        }
    }

    private static void TryDeleteRegistrySubKeyTree(string subKey)
    {
        try { Registry.CurrentUser.DeleteSubKeyTree(subKey, throwOnMissingSubKey: false); } catch { }
    }

    // Pure COM IShellLinkW shortcut creator (zero external dependencies)
    private static void TryCreateShortcut(string shortcutPath, string targetPath, string workingDir, string description)
    {
        try
        {
            var link = (IShellLinkW)new ShellLink();
            link.SetPath(targetPath);
            link.SetWorkingDirectory(workingDir);
            link.SetDescription(description);
            link.SetIconLocation(targetPath, 0);
            var file = (IPersistFile)link;
            file.Save(shortcutPath, false);
        }
        catch
        {
            // Non-fatal if shell COM is unavailable
        }
    }

    [ComImport]
    [Guid("00021401-0000-0000-C000-000000000046")]
    private class ShellLink { }

    [ComImport]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    [Guid("000214F9-0000-0000-C000-000000000046")]
    private interface IShellLinkW
    {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszFile, int cchMaxPath, IntPtr pfd, int fFlags);
        void GetIDList(out IntPtr ppidl);
        void SetIDList(IntPtr pidl);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszName, int cchMaxName);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszDir, int cchMaxPath);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszArgs, int cchMaxPath);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
        void GetHotkey(out short pwHotkey);
        void SetHotkey(short wHotkey);
        void GetShowCmd(out int piShowCmd);
        void SetShowCmd(int iShowCmd);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszIconPath, int cchIconPath, out int piIcon);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, int dwReserved);
        void Resolve(IntPtr hwnd, int fFlags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
    }

    [ComImport]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    [Guid("0000010b-0000-0000-C000-000000000046")]
    private interface IPersistFile
    {
        void GetClassID(out Guid pClassID);
        [PreserveSig] int IsDirty();
        void Load([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, uint dwMode);
        void Save([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, [MarshalAs(UnmanagedType.Bool)] bool fRemember);
        void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string pszFileName);
        void GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string ppszFileName);
    }
}
