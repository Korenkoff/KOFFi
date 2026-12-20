using System.Buffers.Binary;
using System.IO.Compression;

namespace KOFFi.Core.Services;

/// <summary>
/// Fault-tolerant atomic file replacement and bounded archive extraction helpers for Windows NTFS,
/// handling transient sharing violations caused by real-time antivirus / SmartScreen scanners.
/// </summary>
public static class AtomicFileOperations
{
    private static readonly int[] RetryDelaysMs = [45, 110, 240, 500];

    public static void MoveWithRetry(string sourcePath, string destinationPath)
    {
        for (int attempt = 0; ; attempt++)
        {
            try
            {
                File.Move(sourcePath, destinationPath, overwrite: true);
                return;
            }
            catch (Exception ex) when ((ex is IOException or UnauthorizedAccessException) && attempt < RetryDelaysMs.Length)
            {
                Thread.Sleep(RetryDelaysMs[attempt]);
            }
        }
    }

    public static async Task MoveWithRetryAsync(string sourcePath, string destinationPath, CancellationToken ct = default)
    {
        for (int attempt = 0; ; attempt++)
        {
            try
            {
                File.Move(sourcePath, destinationPath, overwrite: true);
                return;
            }
            catch (Exception ex) when ((ex is IOException or UnauthorizedAccessException) && attempt < RetryDelaysMs.Length)
            {
                await Task.Delay(RetryDelaysMs[attempt], ct).ConfigureAwait(false);
            }
        }
    }

    public static void CopyWithRetry(string sourcePath, string destinationPath)
    {
        for (int attempt = 0; ; attempt++)
        {
            try
            {
                File.Copy(sourcePath, destinationPath, overwrite: true);
                return;
            }
            catch (Exception ex) when ((ex is IOException or UnauthorizedAccessException) && attempt < RetryDelaysMs.Length)
            {
                Thread.Sleep(RetryDelaysMs[attempt]);
            }
        }
    }

    public static bool IsValidWindowsPeBytes(ReadOnlySpan<byte> data)
    {
        if (data.Length < 1024 || data[0] != 0x4D || data[1] != 0x5A) // "MZ"
            return false;

        int peOffset = BinaryPrimitives.ReadInt32LittleEndian(data.Slice(0x3C, 4));
        if (peOffset < 0x40 || peOffset > data.Length - 24)
            return false;

        // "PE\0\0"
        return data[peOffset] == 0x50 &&
               data[peOffset + 1] == 0x45 &&
               data[peOffset + 2] == 0x00 &&
               data[peOffset + 3] == 0x00;
    }

    /// <summary>
    /// Extracts a single matching Windows PE executable from an in-memory .zip archive without touching %TEMP%,
    /// enforcing a strict decompressed byte limit (Zip Bomb protection), verifying DOS "MZ" + "PE\0\0" headers,
    /// and atomically replacing destinationExePath.
    /// </summary>
    public static void ExtractValidatedPeFromZipBytes(
        byte[] zipBytes,
        Func<string, bool> fileNamePredicate,
        string destinationExePath,
        int maxUncompressedBytes = 120 * 1024 * 1024)
    {
        ArgumentNullException.ThrowIfNull(zipBytes);
        ArgumentNullException.ThrowIfNull(fileNamePredicate);

        using var zipMs = new MemoryStream(zipBytes, writable: false);
        using var archive = new ZipArchive(zipMs, ZipArchiveMode.Read, leaveOpen: false);

        ZipArchiveEntry? targetEntry = null;
        foreach (var entry in archive.Entries)
        {
            if (string.IsNullOrEmpty(entry.Name)) continue; // directory entry
            if (fileNamePredicate(entry.Name))
            {
                targetEntry = entry;
                break;
            }
        }

        if (targetEntry is null)
            throw new FileNotFoundException("Исполняемый файл не найден внутри архива.");

        if (targetEntry.Length > maxUncompressedBytes)
            throw new InvalidDataException("Размер файла в архиве превышает допустимый лимит безопасности.");

        byte[] extracted;
        using (var entryStream = targetEntry.Open())
        using (var outMs = new MemoryStream(targetEntry.Length is > 0 and <= 64 * 1024 * 1024 ? (int)targetEntry.Length : 65536))
        {
            var buffer = new byte[65536];
            long totalRead = 0;
            int read;
            while ((read = entryStream.Read(buffer, 0, buffer.Length)) > 0)
            {
                totalRead += read;
                if (totalRead > maxUncompressedBytes)
                    throw new InvalidDataException("Превышен лимит распаковки архива (защита от Zip Bomb).");
                outMs.Write(buffer, 0, read);
            }
            extracted = outMs.ToArray();
        }

        if (!IsValidWindowsPeBytes(extracted))
            throw new InvalidDataException($"Повреждён заголовок PE исполняемого файла: {targetEntry.Name}");

        var parentDir = Path.GetDirectoryName(destinationExePath);
        if (!string.IsNullOrEmpty(parentDir))
            Directory.CreateDirectory(parentDir);

        var tmpPath = $"{destinationExePath}.{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllBytes(tmpPath, extracted);
            MoveWithRetry(tmpPath, destinationExePath);
        }
        catch
        {
            try { if (File.Exists(tmpPath)) File.Delete(tmpPath); } catch { }
            throw;
        }
    }
}
