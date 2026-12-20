using System.IO;
using System.Windows;
using KOFFi.Windows.Services;
using Wpf.Ui.Controls;

namespace KOFFi.Windows.Views;

public partial class UninstallWindow : FluentWindow
{
    private readonly string _installDir;
    private readonly string _appDataDir;

    public UninstallWindow()
    {
        InitializeComponent();

        var existing = WindowsInstallationService.GetExistingInstalledInfo();
        _installDir = existing?.InstallDir ?? AppContext.BaseDirectory.TrimEnd('\\', '/');
        _appDataDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "KOFFi");

        InstallPathText.Text = _installDir;
        InstallPathText.ToolTip = _installDir;
    }

    private void CancelBtn_Click(object sender, RoutedEventArgs e) => Close();

    private void UninstallBtn_Click(object sender, RoutedEventArgs e)
    {
        UninstallBtn.IsEnabled = false;
        CancelBtn.IsEnabled = false;
        UninstallBtn.Content = "Удаляем...";

        bool removeData = RemoveUserDataCheck.IsChecked == true;
        WindowsInstallationService.PerformSelfUninstall(_installDir, _appDataDir, removeData);

        Close();
        Application.Current.Shutdown();
    }
}
