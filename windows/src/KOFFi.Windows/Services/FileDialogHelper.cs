using Microsoft.Win32;

namespace KOFFi.Windows.Services;

public static class FileDialogHelper
{
    public static string? PickFile(string title, string filter)
    {
        var dlg = new OpenFileDialog
        {
            Title = title,
            Filter = filter,
            Multiselect = false,
            CheckFileExists = true
        };
        return dlg.ShowDialog() == true ? dlg.FileName : null;
    }

    public static string? PickFolder(string title, string? initialDirectory = null)
    {
        var dlg = new OpenFolderDialog
        {
            Title = title,
            Multiselect = false
        };
        if (!string.IsNullOrEmpty(initialDirectory) && System.IO.Directory.Exists(initialDirectory))
        {
            dlg.InitialDirectory = initialDirectory;
        }
        return dlg.ShowDialog() == true ? dlg.FolderName : null;
    }

    public static string? SaveJsonFile(string defaultName)
    {
        var dlg = new SaveFileDialog
        {
            Title = "Сохранить дамп настроек KOFFi",
            FileName = defaultName,
            Filter = "JSON дамп (*.json)|*.json",
            DefaultExt = ".json",
            AddExtension = true
        };
        return dlg.ShowDialog() == true ? dlg.FileName : null;
    }
}
