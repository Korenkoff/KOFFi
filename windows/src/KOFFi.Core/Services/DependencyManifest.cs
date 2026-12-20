using System.Text.Json;

namespace KOFFi.Core.Services;

public sealed class DependencyState
{
    public string KoffiVersion { get; set; } = "";
    public string Pymobiledevice3Version { get; set; } = "";
    public string PythonSpec { get; set; } = "";
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.UtcNow;
}

/// <summary>
/// Pins external helper dependency versions to each KOFFi release so dependencies never auto-update unexpectedly.
/// Dependencies are only upgraded when a new KOFFi release bumps the pinned version or the user explicitly requests it.
/// </summary>
public static class DependencyManifest
{
    public const string PinnedPymobiledevice3Version = "11.77.5";
    public const string PinnedPythonVersion = "3.12";
    public const string PinnedArm64PythonSpec = "cpython-3.12-windows-x86_64-none";

    private static readonly JsonSerializerOptions JsonOpts = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        WriteIndented = true
    };

    public static string GetPinnedPymobiledevice3PackageSpec() => $"pymobiledevice3=={PinnedPymobiledevice3Version}";

    public static string GetStatePath(string appDataDir) => Path.Combine(appDataDir, "deps_state.json");

    public static DependencyState? LoadState(string appDataDir)
    {
        var path = GetStatePath(appDataDir);
        if (!File.Exists(path)) return null;
        try
        {
            return JsonSerializer.Deserialize<DependencyState>(File.ReadAllText(path), JsonOpts);
        }
        catch
        {
            return null;
        }
    }

    public static void SaveState(string appDataDir, string koffiVersion, string pythonSpec, string? installedPymdVersion = null)
    {
        try
        {
            Directory.CreateDirectory(appDataDir);
            var state = new DependencyState
            {
                KoffiVersion = koffiVersion,
                Pymobiledevice3Version = string.IsNullOrWhiteSpace(installedPymdVersion)
                    ? PinnedPymobiledevice3Version
                    : installedPymdVersion.Trim(),
                PythonSpec = pythonSpec,
                UpdatedAt = DateTimeOffset.UtcNow
            };
            var path = GetStatePath(appDataDir);
            var tmp = path + ".tmp";
            try
            {
                File.WriteAllText(tmp, JsonSerializer.Serialize(state, JsonOpts));
                AtomicFileOperations.MoveWithRetry(tmp, path);
            }
            catch
            {
                try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            }
        }
        catch
        {
            // Non-fatal
        }
    }

    /// <summary>
    /// Returns true ONLY when a newer KOFFi version was installed whose pinned dependency version
    /// is newer than what was previously installed. Never triggers on the same KOFFi version.
    /// </summary>
    public static bool NeedsDependencyUpgrade(DependencyState? recorded, string currentKoffiVersion)
    {
        if (recorded is null) return false;
        if (string.IsNullOrWhiteSpace(recorded.KoffiVersion) || string.IsNullOrWhiteSpace(recorded.Pymobiledevice3Version))
            return false;

        bool koffiWasUpgraded = CatalogParser.IsNewerVersion(currentKoffiVersion, recorded.KoffiVersion);
        if (!koffiWasUpgraded) return false;

        return CatalogParser.IsNewerVersion(PinnedPymobiledevice3Version, recorded.Pymobiledevice3Version);
    }
}
