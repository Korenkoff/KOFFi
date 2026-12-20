using KOFFi.Core.Models;

namespace KOFFi.Core.Services;

public interface IPlatformServices
{
    void InvokeOnUI(Action action);
    Task InvokeOnUIAsync(Action action);
    Task<T> InvokeOnUIAsync<T>(Func<T> func);
    bool IsApplicationActive();
    string GetMachineIdentifier();
    string GetAppDataDirectory();
    string GetDefaultDownloadsDirectory();
    string GetAppBaseDirectory();
    bool MoveToTrash(string path);
    void OpenFolder(string path);
    void RevealFileInExplorer(string filePath);
    void DeleteAccountWebData(Guid accountId);
    void SyncExpiringSignatureNotifications(IReadOnlyList<SignedAppRecord> records);
    void StartUsbMonitor(Action onDeviceChanged);
    void StopUsbMonitor();
    bool IsAppleMobileDeviceServiceReady();
}

/// <summary>
/// Default headless/test implementation of IPlatformServices so KOFFi.Core runs cleanly in unit tests.
/// </summary>
public sealed class HeadlessPlatformServices : IPlatformServices
{
    private readonly string _appData;
    private readonly string _downloads;
    private readonly string _baseDir;

    public HeadlessPlatformServices(string? appData = null, string? downloads = null, string? baseDir = null)
    {
        _appData = appData ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "KOFFi");
        _downloads = downloads ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", "KOFFi");
        _baseDir = baseDir ?? AppContext.BaseDirectory;
    }

    public void InvokeOnUI(Action action) => action();
    public Task InvokeOnUIAsync(Action action) { action(); return Task.CompletedTask; }
    public Task<T> InvokeOnUIAsync<T>(Func<T> func) => Task.FromResult(func());
    public bool IsApplicationActive() => true;
    public string GetMachineIdentifier() => $"{Environment.MachineName}::{Environment.UserName}";
    public string GetAppDataDirectory() => _appData;
    public string GetDefaultDownloadsDirectory() => _downloads;
    public string GetAppBaseDirectory() => _baseDir;

    public bool MoveToTrash(string path)
    {
        try
        {
            if (File.Exists(path)) File.Delete(path);
            return true;
        }
        catch
        {
            return false;
        }
    }

    public void OpenFolder(string path) { }
    public void RevealFileInExplorer(string filePath) { }
    public void DeleteAccountWebData(Guid accountId) { }
    public void SyncExpiringSignatureNotifications(IReadOnlyList<SignedAppRecord> records) { }
    public void StartUsbMonitor(Action onDeviceChanged) { }
    public void StopUsbMonitor() { }
    public bool IsAppleMobileDeviceServiceReady() => true;
}
