using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;

namespace KOFFi.Windows.Services;

/// <summary>
/// Reliable modal dialog helper for WPF-UI FluentWindow on Windows 11 (including Parallels/VMware).
/// Ensures the HWND is initialized before entering the modal loop and triggers a clean first-frame layout pass.
/// </summary>
public static class DialogHelper
{
    public static bool? ShowModal(Window? owner, Window dialog)
    {
        if (owner is not null && owner != dialog && owner.IsLoaded)
        {
            dialog.Owner = owner;
        }

        dialog.Loaded += OnDialogLoaded;
        try
        {
            _ = new WindowInteropHelper(dialog).EnsureHandle();
            return dialog.ShowDialog();
        }
        finally
        {
            dialog.Loaded -= OnDialogLoaded;
        }
    }

    private static void OnDialogLoaded(object sender, RoutedEventArgs e)
    {
        if (sender is Window win)
        {
            win.Dispatcher.BeginInvoke(DispatcherPriority.Render, () =>
            {
                win.InvalidateMeasure();
                win.InvalidateArrange();
                win.InvalidateVisual();
                win.UpdateLayout();
            });
        }
    }
}
