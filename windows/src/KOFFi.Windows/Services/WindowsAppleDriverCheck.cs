using System.IO;
using System.Net;
using System.Net.Sockets;
using Microsoft.Win32;

namespace KOFFi.Windows.Services;

/// <summary>
/// Checks whether Apple Mobile Device Support (iTunes / Apple Devices USB driver & usbmuxd) is present on Windows.
/// Checks fast sub-millisecond Registry and filesystem markers first before falling back to a bounded 80ms TCP probe.
/// </summary>
public static class WindowsAppleDriverCheck
{
    public static bool IsAppleUsbDriverInstalled()
    {
        try
        {
            // 1. Classic Apple Mobile Device Service / Apple USB driver in Services registry (< 0.1 ms)
            using var svc = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\Apple Mobile Device Service");
            if (svc is not null) return true;

            using var usbDrv = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\USBAAPL64");
            if (usbDrv is not null) return true;

            // 2. Classic Mobile Device Support DLLs on disk
            var commonFiles = Environment.GetFolderPath(Environment.SpecialFolder.CommonProgramFiles);
            if (!string.IsNullOrEmpty(commonFiles) && Directory.Exists(Path.Combine(commonFiles, "Apple", "Mobile Device Support")))
                return true;

            // 3. Official Microsoft Store AppX package registration (no false positives from uninstalled remnants)
            using var appxKey = Registry.CurrentUser.OpenSubKey(
                @"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages");
            if (appxKey is not null)
            {
                foreach (var name in appxKey.GetSubKeyNames())
                {
                    if (name.StartsWith("AppleInc.AppleDevices", StringComparison.OrdinalIgnoreCase) ||
                        name.StartsWith("AppleInc.iTunes", StringComparison.OrdinalIgnoreCase))
                    {
                        return true;
                    }
                }
            }

            // 4. Fallback live usbmuxd socket probe (127.0.0.1:27015) for portable/standalone usbmuxd setups
            if (IsUsbmuxdPortListening()) return true;
        }
        catch
        {
            // Ignore registry/socket errors
        }
        return false;
    }

    private static bool IsUsbmuxdPortListening()
    {
        try
        {
            using var client = new TcpClient();
            using var cts = new CancellationTokenSource(millisecondsDelay: 80);
            client.ConnectAsync(IPAddress.Loopback, 27015, cts.Token).AsTask().GetAwaiter().GetResult();
            return client.Connected;
        }
        catch
        {
            return false;
        }
    }
}
