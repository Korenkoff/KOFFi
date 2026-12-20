using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;

namespace KOFFi.Windows.Services;

/// <summary>
/// Event-driven Apple USB device monitor (VID_05AC) using Win32 WM_DEVICECHANGE + RegisterDeviceNotification.
/// Consumes ~0% CPU when idle and reacts immediately to iPhone/iPad cable attach/detach.
/// </summary>
public sealed class WindowsUsbMonitor : IDisposable
{
    private const int WmDeviceChange = 0x0219;
    private const int DbtDeviceArrival = 0x8000;
    private const int DbtDeviceRemoveComplete = 0x8004;
    private const int DbtDevNodesChanged = 0x0007;
    private const int DbtDevTypDeviceInterface = 0x00000005;

    // GUID_DEVINTERFACE_USB_DEVICE
    private static readonly Guid UsbDeviceInterfaceGuid = new("A5DCBF10-6530-11D2-901F-00C04FB951ED");

    private HwndSource? _hwndSource;
    private IntPtr _notificationHandle = IntPtr.Zero;
    private Action? _onChange;
    private CancellationTokenSource? _debounceCts;
    private CancellationTokenSource? _followUpCts;
    private readonly object _lock = new();

    public void AttachToWindow(Window window)
    {
        var helper = new WindowInteropHelper(window);
        if (helper.Handle == IntPtr.Zero) return;
        AttachHandle(helper.Handle);
    }

    private void AttachHandle(IntPtr hwnd)
    {
        Detach();
        _hwndSource = HwndSource.FromHwnd(hwnd);
        if (_hwndSource is null) return;
        _hwndSource.AddHook(WndProc);

        var filter = new DevBroadcastDeviceInterface
        {
            Size = Marshal.SizeOf<DevBroadcastDeviceInterface>(),
            DeviceType = DbtDevTypDeviceInterface,
            Reserved = 0,
            ClassGuid = UsbDeviceInterfaceGuid
        };

        IntPtr buffer = Marshal.AllocHGlobal(filter.Size);
        try
        {
            Marshal.StructureToPtr(filter, buffer, false);
            _notificationHandle = RegisterDeviceNotification(hwnd, buffer, 0);
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    public void Start(Action onChange)
    {
        lock (_lock)
        {
            _onChange = onChange;
        }
    }

    public void Stop()
    {
        lock (_lock)
        {
            _onChange = null;
            _debounceCts?.Cancel();
            _debounceCts = null;
            _followUpCts?.Cancel();
            _followUpCts = null;
        }
        Detach();
    }

    private void Detach()
    {
        if (_notificationHandle != IntPtr.Zero)
        {
            UnregisterDeviceNotification(_notificationHandle);
            _notificationHandle = IntPtr.Zero;
        }
        if (_hwndSource is not null)
        {
            _hwndSource.RemoveHook(WndProc);
            _hwndSource = null;
        }
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WmDeviceChange)
        {
            int evt = unchecked((int)(wParam.ToInt64() & 0xFFFF));
            if (evt == DbtDeviceArrival || evt == DbtDeviceRemoveComplete)
            {
                if (IsAppleUsbEvent(lParam))
                {
                    ScheduleNotification(isAttach: evt == DbtDeviceArrival);
                }
            }
            else if (evt == DbtDevNodesChanged && _notificationHandle == IntPtr.Zero)
            {
                // Fallback if RegisterDeviceNotification failed
                ScheduleNotification(isAttach: true);
            }
        }
        return IntPtr.Zero;
    }

    private static bool IsAppleUsbEvent(IntPtr lParam)
    {
        if (lParam == IntPtr.Zero) return true;
        try
        {
            var header = Marshal.PtrToStructure<DevBroadcastHdr>(lParam);
            if (header.DeviceType != DbtDevTypDeviceInterface) return false;

            int nameOffset = Marshal.OffsetOf<DevBroadcastDeviceInterfaceW>(nameof(DevBroadcastDeviceInterfaceW.Name)).ToInt32();
            if (header.Size < nameOffset + 2) return false;
            var devicePath = Marshal.PtrToStringUni(lParam + nameOffset) ?? "";
            // Apple Vendor ID 0x05AC -> VID_05AC
            return devicePath.Contains("VID_05AC", StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return true;
        }
    }

    private void ScheduleNotification(bool isAttach)
    {
        Action? callback;
        CancellationToken primaryToken;
        CancellationToken? followUpToken = null;

        lock (_lock)
        {
            callback = _onChange;
            if (callback is null) return;

            _debounceCts?.Cancel();
            _followUpCts?.Cancel();

            _debounceCts = new CancellationTokenSource();
            primaryToken = _debounceCts.Token;

            if (isAttach)
            {
                _followUpCts = new CancellationTokenSource();
                followUpToken = _followUpCts.Token;
            }
        }

        // Allow Apple Mobile Device Service / usbmuxd ~650ms after USB event to complete handshake
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(isAttach ? 650 : 300, primaryToken).ConfigureAwait(false);
                callback();
            }
            catch (OperationCanceledException) { }
        });

        // Follow-up check at 2.1s on attach in case iPhone appears slightly later in usbmuxd
        if (followUpToken.HasValue)
        {
            var token = followUpToken.Value;
            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(2100, token).ConfigureAwait(false);
                    callback();
                }
                catch (OperationCanceledException) { }
            });
        }
    }

    public void Dispose() => Stop();

    [StructLayout(LayoutKind.Sequential)]
    private struct DevBroadcastHdr
    {
        public int Size;
        public int DeviceType;
        public int Reserved;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DevBroadcastDeviceInterface
    {
        public int Size;
        public int DeviceType;
        public int Reserved;
        public Guid ClassGuid;
        public short Name;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DevBroadcastDeviceInterfaceW
    {
        public int Size;
        public int DeviceType;
        public int Reserved;
        public Guid ClassGuid;
        public char Name;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr RegisterDeviceNotification(IntPtr recipient, IntPtr notificationFilter, int flags);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UnregisterDeviceNotification(IntPtr handle);
}
