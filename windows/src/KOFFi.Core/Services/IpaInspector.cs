using System.Buffers.Binary;
using System.IO.Compression;
using KOFFi.Core.Models;

namespace KOFFi.Core.Services;

/// <summary>
/// Pure C# .ipa inspector: extracts Info.plist (XML or binary), checks Mach-O FairPlay encryption (cryptid),
/// and extracts app icon metadata/PNGs without needing external unzip.
/// </summary>
public static class IpaInspector
{
    public static Task<InspectedIpaInfo> InspectAsync(string ipaPath, bool checkDrm = true, CancellationToken ct = default)
    {
        return Task.Run(() => Inspect(ipaPath, checkDrm), ct);
    }

    public static InspectedIpaInfo Inspect(string ipaPath, bool checkDrm = true)
    {
        var fallbackName = Path.GetFileNameWithoutExtension(ipaPath);
        long fileSize = 0;
        try
        {
            fileSize = new FileInfo(ipaPath).Length;
        }
        catch
        {
            // Ignore
        }

        try
        {
            using var archive = ZipFile.OpenRead(ipaPath);
            if (archive.Entries.Count > 65_536)
            {
                return new InspectedIpaInfo(ipaPath, fallbackName, "", "", "", fileSize, false, IsValidIpa: false);
            }

            var infoEntry = archive.Entries.FirstOrDefault(e =>
            {
                var full = e.FullName.Replace('\\', '/');
                if (full.Contains("..", StringComparison.Ordinal)) return false;
                if (!full.StartsWith("Payload/", StringComparison.Ordinal) ||
                    !full.EndsWith(".app/Info.plist", StringComparison.Ordinal))
                    return false;
                return full.Split('/', StringSplitOptions.RemoveEmptyEntries).Length == 3;
            });

            if (infoEntry is null || infoEntry.Length > 8 * 1024 * 1024)
            {
                return new InspectedIpaInfo(ipaPath, fallbackName, "", "", "", fileSize, false, IsValidIpa: false);
            }

            var plistBytes = ReadAllBytes(infoEntry, maxBytes: 4 * 1024 * 1024);
            var plist = BinaryPlistReader.ReadDictionary(plistBytes);

            var displayName = BinaryPlistReader.GetString(plist, "CFBundleDisplayName");
            var bundleName = BinaryPlistReader.GetString(plist, "CFBundleName");
            var bundleId = BinaryPlistReader.GetString(plist, "CFBundleIdentifier");
            var version = BinaryPlistReader.GetString(plist, "CFBundleShortVersionString");
            var minOS = BinaryPlistReader.GetString(plist, "MinimumOSVersion");

            bool isEncrypted = false;
            if (checkDrm)
            {
                var execName = BinaryPlistReader.GetString(plist, "CFBundleExecutable");
                if (!string.IsNullOrEmpty(execName) &&
                    !execName.Contains('/') &&
                    !execName.Contains('\\') &&
                    !execName.Contains("..", StringComparison.Ordinal))
                {
                    var normalizedInfo = infoEntry.FullName.Replace('\\', '/');
                    var appDir = normalizedInfo[..^"/Info.plist".Length];
                    var binaryPath = $"{appDir}/{execName}";
                    var binEntry = archive.Entries.FirstOrDefault(e =>
                        string.Equals(e.FullName.Replace('\\', '/'), binaryPath, StringComparison.Ordinal));
                    if (binEntry is not null && binEntry.Length is >= 28 and <= 512L * 1024 * 1024)
                    {
                        using var binStream = binEntry.Open();
                        isEncrypted = IsMachOFairPlayEncrypted(binStream);
                    }
                }
            }

            var finalName = !string.IsNullOrEmpty(displayName)
                ? displayName
                : (!string.IsNullOrEmpty(bundleName) ? bundleName : fallbackName);

            return new InspectedIpaInfo(ipaPath, finalName, bundleId, version, minOS, fileSize, isEncrypted, IsValidIpa: true);
        }
        catch
        {
            return new InspectedIpaInfo(ipaPath, fallbackName, "", "", "", fileSize, false, IsValidIpa: false);
        }
    }

    public static bool IsMachOFairPlayEncrypted(byte[] data)
    {
        if (data.Length < 28) return false;
        using var ms = new MemoryStream(data, writable: false);
        return IsMachOFairPlayEncrypted(ms);
    }

    /// <summary>
    /// Forward-only streaming Mach-O FairPlay (LC_ENCRYPTION_INFO / LC_ENCRYPTION_INFO_64 cryptid) inspector.
    /// Supports Thin 32/64-bit (LE & BE), Universal Fat 32-bit (0xCAFEBABE), and Universal Fat 64-bit (0xCAFEBABF)
    /// across arbitrary slice offsets up to 512 MB with zero disk unpacking.
    /// </summary>
    public static bool IsMachOFairPlayEncrypted(Stream stream, long maxStreamBytes = 512L * 1024 * 1024)
    {
        const int MaxSliceHeaderWindow = 256 * 1024;
        long streamPos = 0;

        int ReadUpTo(Span<byte> dest)
        {
            int total = 0;
            while (total < dest.Length && streamPos < maxStreamBytes)
            {
                int canRead = (int)Math.Min(dest.Length - total, maxStreamBytes - streamPos);
                int r = stream.Read(dest.Slice(total, canRead));
                if (r <= 0) break;
                total += r;
                streamPos += r;
            }
            return total;
        }

        bool SkipForwardTo(long targetOffset, byte[] skipBuf)
        {
            if (targetOffset < streamPos || targetOffset > maxStreamBytes) return false;
            if (targetOffset == streamPos) return true;

            if (stream.CanSeek)
            {
                stream.Seek(targetOffset - streamPos, SeekOrigin.Current);
                streamPos = targetOffset;
                return true;
            }

            while (streamPos < targetOffset)
            {
                int toSkip = (int)Math.Min(skipBuf.Length, targetOffset - streamPos);
                int r = stream.Read(skipBuf, 0, toSkip);
                if (r <= 0) return false;
                streamPos += r;
            }
            return true;
        }

        static bool ReadU32(ReadOnlySpan<byte> buf, int offset, bool bigEndian, out uint value)
        {
            if (offset < 0 || offset + 4 > buf.Length) { value = 0; return false; }
            var s = buf.Slice(offset, 4);
            value = bigEndian ? BinaryPrimitives.ReadUInt32BigEndian(s) : BinaryPrimitives.ReadUInt32LittleEndian(s);
            return true;
        }

        static bool ReadU64(ReadOnlySpan<byte> buf, int offset, bool bigEndian, out ulong value)
        {
            if (offset < 0 || offset + 8 > buf.Length) { value = 0; return false; }
            var s = buf.Slice(offset, 8);
            value = bigEndian ? BinaryPrimitives.ReadUInt64BigEndian(s) : BinaryPrimitives.ReadUInt64LittleEndian(s);
            return true;
        }

        static bool CheckThinSlice(ReadOnlySpan<byte> sliceHeader)
        {
            if (!ReadU32(sliceHeader, 0, false, out var magicLE)) return false;

            int headerSize;
            bool bigEndian;
            switch (magicLE)
            {
                case 0xFEEDFACFu: headerSize = 32; bigEndian = false; break;
                case 0xCFFAEDFEu: headerSize = 32; bigEndian = true; break;
                case 0xFEEDFACEu: headerSize = 28; bigEndian = false; break;
                case 0xCEFAEDFEu: headerSize = 28; bigEndian = true; break;
                default: return false;
            }

            if (!ReadU32(sliceHeader, 16, bigEndian, out var ncmds)) return false;
            uint maxCmds = Math.Min(ncmds, 4096u);
            int offset = headerSize;

            for (uint i = 0; i < maxCmds; i++)
            {
                if (!ReadU32(sliceHeader, offset, bigEndian, out var cmd) ||
                    !ReadU32(sliceHeader, offset + 4, bigEndian, out var cmdSize) ||
                    cmdSize < 8 || cmdSize > (uint)sliceHeader.Length)
                    break;

                if ((cmd == 0x21u || cmd == 0x2Cu) &&
                    ReadU32(sliceHeader, offset + 16, bigEndian, out var cryptid) &&
                    cryptid != 0)
                {
                    return true;
                }

                long next = (long)offset + cmdSize;
                if (next >= sliceHeader.Length) break;
                offset = (int)next;
            }
            return false;
        }

        var initialWindow = new byte[MaxSliceHeaderWindow];
        int initialLen = ReadUpTo(initialWindow);
        if (initialLen < 28) return false;

        var initSpan = initialWindow.AsSpan(0, initialLen);
        if (!ReadU32(initSpan, 0, false, out var topMagicLE)) return false;

        bool isFat32 = topMagicLE is 0xBEBAFECA or 0xCAFEBABE;
        bool isFat64 = topMagicLE is 0xBFBAFECA or 0xCAFEBABF;

        if (!isFat32 && !isFat64)
        {
            return CheckThinSlice(initSpan);
        }

        bool fatBigEndian = topMagicLE is 0xBEBAFECA or 0xBFBAFECA;
        if (!ReadU32(initSpan, 4, fatBigEndian, out var nfatRaw) || nfatRaw == 0)
            return false;

        int sliceCount = (int)Math.Min(nfatRaw, 32u);
        int entrySize = isFat64 ? 32 : 20;
        if (8 + sliceCount * entrySize > initialLen) return false;

        var slices = new List<(long Offset, long Size)>(sliceCount);
        for (int i = 0; i < sliceCount; i++)
        {
            int entryPos = 8 + i * entrySize;
            long sliceOff;
            long sliceSz;
            if (isFat64)
            {
                if (!ReadU64(initSpan, entryPos + 8, fatBigEndian, out var off64) ||
                    !ReadU64(initSpan, entryPos + 16, fatBigEndian, out var sz64))
                    continue;
                if (off64 > (ulong)maxStreamBytes) continue;
                sliceOff = (long)off64;
                sliceSz = (long)Math.Min(sz64, (ulong)maxStreamBytes);
            }
            else
            {
                if (!ReadU32(initSpan, entryPos + 8, fatBigEndian, out var off32) ||
                    !ReadU32(initSpan, entryPos + 12, fatBigEndian, out var sz32))
                    continue;
                sliceOff = off32;
                sliceSz = sz32;
            }

            if (sliceOff >= 28 && sliceOff < maxStreamBytes)
            {
                slices.Add((sliceOff, sliceSz > 0 ? sliceSz : MaxSliceHeaderWindow));
            }
        }

        slices.Sort((a, b) => a.Offset.CompareTo(b.Offset));

        byte[]? skipScratch = null;
        byte[]? sliceBuf = null;

        foreach (var (sliceOff, sliceSz) in slices)
        {
            int wantLen = (int)Math.Min(MaxSliceHeaderWindow, Math.Max(28L, sliceSz));

            // Fast path: slice header already lies entirely inside initialWindow
            if (sliceOff + wantLen <= initialLen)
            {
                if (CheckThinSlice(initSpan.Slice((int)sliceOff, wantLen)))
                    return true;
                continue;
            }

            // Slice overlaps the boundary of initialWindow or starts beyond initialLen
            sliceBuf ??= new byte[MaxSliceHeaderWindow];
            int copied = 0;
            if (sliceOff < initialLen)
            {
                copied = (int)(initialLen - sliceOff);
                Buffer.BlockCopy(initialWindow, (int)sliceOff, sliceBuf, 0, copied);
            }
            else if (sliceOff > streamPos)
            {
                skipScratch ??= new byte[32 * 1024];
                if (!SkipForwardTo(sliceOff, skipScratch))
                    break;
            }
            else if (sliceOff < streamPos)
            {
                // Overlapping duplicate slice offset already passed
                continue;
            }

            int more = ReadUpTo(sliceBuf.AsSpan(copied, wantLen - copied));
            int totalSliceHeader = copied + more;
            if (totalSliceHeader >= 28 && CheckThinSlice(sliceBuf.AsSpan(0, totalSliceHeader)))
                return true;
        }

        return false;
    }

    public static (string? IconUrl, byte[]? EmbeddedPngBytes) ExtractIconSourceFromIpa(string ipaPath)
    {
        try
        {
            using var archive = ZipFile.OpenRead(ipaPath);
            if (archive.Entries.Count > 65_536) return (null, null);

            var metaEntry = archive.Entries.FirstOrDefault(e =>
                string.Equals(e.FullName.Replace('\\', '/'), "iTunesMetadata.plist", StringComparison.OrdinalIgnoreCase));
            if (metaEntry is not null && metaEntry.Length <= 4 * 1024 * 1024)
            {
                var plistBytes = ReadAllBytes(metaEntry, maxBytes: 2 * 1024 * 1024);
                var plist = BinaryPlistReader.ReadDictionary(plistBytes);
                var rawUrl = BinaryPlistReader.GetString(plist, "softwareIcon57x57URL");
                var httpsUrl = CatalogParser.NormalizeHttpsUrl(rawUrl);
                if (!string.IsNullOrEmpty(httpsUrl))
                {
                    return (httpsUrl, null);
                }
            }

            var candidates = archive.Entries
                .Select(e => (Entry: e, Full: e.FullName.Replace('\\', '/')))
                .Where(x =>
                {
                    if (x.Full.Contains("..", StringComparison.Ordinal)) return false;
                    var low = x.Full.ToLowerInvariant();
                    if (low == "itunesartwork") return true;
                    if (!low.StartsWith("payload/", StringComparison.Ordinal) || !low.EndsWith(".png", StringComparison.Ordinal))
                        return false;
                    var segments = x.Full.Split('/', StringSplitOptions.RemoveEmptyEntries);
                    if (segments.Length != 3 || !segments[1].EndsWith(".app", StringComparison.OrdinalIgnoreCase))
                        return false;
                    var fileLow = segments[2].ToLowerInvariant();
                    return fileLow.Contains("appicon", StringComparison.Ordinal) ||
                           fileLow.StartsWith("icon", StringComparison.Ordinal);
                })
                .OrderByDescending(x =>
                {
                    var a = x.Full;
                    int score = 0;
                    if (a.Contains("appicon", StringComparison.OrdinalIgnoreCase) ||
                        a.Equals("itunesartwork", StringComparison.OrdinalIgnoreCase))
                        score += 4;
                    if (a.Contains("60x60@3x", StringComparison.OrdinalIgnoreCase) ||
                        a.Contains("76x76@2x", StringComparison.OrdinalIgnoreCase) ||
                        a.Equals("itunesartwork", StringComparison.OrdinalIgnoreCase))
                        score += 3;
                    else if (a.Contains("@3x", StringComparison.OrdinalIgnoreCase))
                        score += 2;
                    else if (a.Contains("@2x", StringComparison.OrdinalIgnoreCase))
                        score += 1;
                    return score;
                })
                .ToList();

            foreach (var c in candidates)
            {
                var bytes = ReadAllBytes(c.Entry, maxBytes: 2 * 1024 * 1024);
                if (bytes.Length <= 64) continue;
                if (IsStandardImage(bytes))
                {
                    return (null, bytes);
                }
                if (IsCgbiPng(bytes))
                {
                    var converted = UncrushCgbiPng(bytes);
                    if (converted is { Length: > 64 })
                    {
                        return (null, converted);
                    }
                }
            }
        }
        catch
        {
            // Ignore
        }

        return (null, null);
    }

    private static bool IsStandardImage(byte[] bytes)
    {
        // JPEG
        if (bytes[0] == 0xFF && bytes[1] == 0xD8) return true;
        // Standard PNG (not Apple CgBI)
        if (IsPngSignature(bytes))
        {
            return !IsCgbiPng(bytes);
        }
        return false;
    }

    private static bool IsPngSignature(byte[] bytes) =>
        bytes.Length >= 24 &&
        bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 &&
        bytes[4] == 0x0D && bytes[5] == 0x0A && bytes[6] == 0x1A && bytes[7] == 0x0A;

    public static bool IsCgbiPng(byte[] bytes) =>
        IsPngSignature(bytes) &&
        bytes[12] == (byte)'C' && bytes[13] == (byte)'g' && bytes[14] == (byte)'B' && bytes[15] == (byte)'I';

    /// <summary>
    /// Converts Apple CgBI-crushed iOS PNGs (raw DEFLATE IDAT + premultiplied BGRA) into standard PNGs
    /// readable by Windows WPF BitmapImage without any native dependencies.
    /// </summary>
    public static byte[]? UncrushCgbiPng(byte[] data)
    {
        if (!IsPngSignature(data)) return null;

        try
        {
            bool hasCgbi = false;
            byte[]? ihdr = null;
            using var idatRaw = new MemoryStream();

            int pos = 8;
            while (pos + 12 <= data.Length)
            {
                uint chunkLen = BinaryPrimitives.ReadUInt32BigEndian(data.AsSpan(pos, 4));
                var typeSpan = data.AsSpan(pos + 4, 4);
                int dataStart = pos + 8;
                long nextPos = (long)dataStart + chunkLen + 4;
                if (chunkLen > 32 * 1024 * 1024 || nextPos > data.Length) return null;

                if (typeSpan.SequenceEqual("CgBI"u8))
                {
                    hasCgbi = true;
                }
                else if (typeSpan.SequenceEqual("IHDR"u8) && chunkLen == 13)
                {
                    ihdr = data.AsSpan(dataStart, 13).ToArray();
                }
                else if (typeSpan.SequenceEqual("IDAT"u8))
                {
                    if (idatRaw.Length + chunkLen > 16 * 1024 * 1024) return null;
                    idatRaw.Write(data, dataStart, (int)chunkLen);
                }
                else if (typeSpan.SequenceEqual("IEND"u8))
                {
                    break;
                }

                pos = (int)nextPos;
            }

            if (!hasCgbi) return data;
            if (ihdr is null || idatRaw.Length == 0) return null;

            int width = BinaryPrimitives.ReadInt32BigEndian(ihdr.AsSpan(0, 4));
            int height = BinaryPrimitives.ReadInt32BigEndian(ihdr.AsSpan(4, 4));
            byte bitDepth = ihdr[8];
            byte colorType = ihdr[9];
            byte interlace = ihdr[12];

            if (width <= 0 || height <= 0 || width > 4096 || height > 4096) return null;
            if (bitDepth != 8 || (colorType != 6 && colorType != 2) || interlace != 0) return null;

            int bpp = colorType == 6 ? 4 : 3;
            int rowBytes = width * bpp;
            long expectedLen64 = (long)height * (1L + rowBytes);
            if (expectedLen64 <= 0 || expectedLen64 > 64L * 1024 * 1024) return null;
            int expectedLen = (int)expectedLen64;

            byte[] inflated = InflateRawOrZlib(idatRaw.ToArray(), expectedLen);
            if (inflated.Length < expectedLen) return null;

            // Undo PNG scanline filters on BGRA/BGR data
            var pixels = new byte[height * rowBytes];
            for (int y = 0; y < height; y++)
            {
                int srcRow = y * (1 + rowBytes);
                byte filter = inflated[srcRow];
                int dstRow = y * rowBytes;
                int prevRow = (y - 1) * rowBytes;

                for (int x = 0; x < rowBytes; x++)
                {
                    byte raw = inflated[srcRow + 1 + x];
                    byte a = x >= bpp ? pixels[dstRow + x - bpp] : (byte)0;
                    byte b = y > 0 ? pixels[prevRow + x] : (byte)0;
                    byte c = (x >= bpp && y > 0) ? pixels[prevRow + x - bpp] : (byte)0;

                    pixels[dstRow + x] = filter switch
                    {
                        0 => raw,
                        1 => (byte)(raw + a),
                        2 => (byte)(raw + b),
                        3 => (byte)(raw + ((a + b) >> 1)),
                        4 => (byte)(raw + PaethPredictor(a, b, c)),
                        _ => raw
                    };
                }
            }

            // Convert premultiplied BGRA (or BGR) to straight RGBA (or RGB)
            if (bpp == 4)
            {
                for (int i = 0; i < pixels.Length; i += 4)
                {
                    byte bl = pixels[i];
                    byte gr = pixels[i + 1];
                    byte rd = pixels[i + 2];
                    byte al = pixels[i + 3];

                    if (al == 0)
                    {
                        pixels[i] = 0;
                        pixels[i + 1] = 0;
                        pixels[i + 2] = 0;
                    }
                    else if (al < 255)
                    {
                        pixels[i] = (byte)Math.Min(255, (rd * 255 + al / 2) / al);
                        pixels[i + 1] = (byte)Math.Min(255, (gr * 255 + al / 2) / al);
                        pixels[i + 2] = (byte)Math.Min(255, (bl * 255 + al / 2) / al);
                    }
                    else
                    {
                        pixels[i] = rd;
                        pixels[i + 1] = gr;
                        pixels[i + 2] = bl;
                    }
                }
            }
            else
            {
                for (int i = 0; i < pixels.Length; i += 3)
                {
                    (pixels[i], pixels[i + 2]) = (pixels[i + 2], pixels[i]);
                }
            }

            // Compress scanlines (filter = 0) with standard ZLibStream
            byte[] compressedIdat;
            using (var zOut = new MemoryStream())
            {
                using (var zStream = new ZLibStream(zOut, CompressionLevel.Fastest, leaveOpen: true))
                {
                    for (int y = 0; y < height; y++)
                    {
                        zStream.WriteByte(0);
                        zStream.Write(pixels, y * rowBytes, rowBytes);
                    }
                }
                compressedIdat = zOut.ToArray();
            }

            // Assemble standard PNG
            using var png = new MemoryStream(8 + 25 + 12 + compressedIdat.Length + 12);
            png.Write([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
            WritePngChunk(png, "IHDR"u8, ihdr);
            WritePngChunk(png, "IDAT"u8, compressedIdat);
            WritePngChunk(png, "IEND"u8, []);
            return png.ToArray();
        }
        catch
        {
            return null;
        }
    }

    private static byte[] InflateRawOrZlib(byte[] compressed, int maxOutput)
    {
        try
        {
            using var src = new MemoryStream(compressed);
            using var deflate = new DeflateStream(src, CompressionMode.Decompress);
            using var dst = new MemoryStream(maxOutput);
            var buf = new byte[16384];
            int total = 0;
            while (total < maxOutput)
            {
                int r = deflate.Read(buf, 0, Math.Min(buf.Length, maxOutput - total));
                if (r <= 0) break;
                dst.Write(buf, 0, r);
                total += r;
            }
            if (dst.Length >= maxOutput) return dst.ToArray();
        }
        catch { }

        // Fallback if IDAT actually retained zlib headers
        try
        {
            using var src = new MemoryStream(compressed);
            using var zlib = new ZLibStream(src, CompressionMode.Decompress);
            using var dst = new MemoryStream(maxOutput);
            var buf = new byte[16384];
            int total = 0;
            while (total < maxOutput)
            {
                int r = zlib.Read(buf, 0, Math.Min(buf.Length, maxOutput - total));
                if (r <= 0) break;
                dst.Write(buf, 0, r);
                total += r;
            }
            return dst.ToArray();
        }
        catch
        {
            return [];
        }
    }

    private static byte PaethPredictor(byte a, byte b, byte c)
    {
        int p = a + b - c;
        int pa = Math.Abs(p - a);
        int pb = Math.Abs(p - b);
        int pc = Math.Abs(p - c);
        if (pa <= pb && pa <= pc) return a;
        if (pb <= pc) return b;
        return c;
    }

    private static readonly uint[] Crc32Table = BuildCrc32Table();

    private static uint[] BuildCrc32Table()
    {
        var table = new uint[256];
        for (uint i = 0; i < 256; i++)
        {
            uint c = i;
            for (int k = 0; k < 8; k++)
                c = (c & 1) != 0 ? 0xEDB88320u ^ (c >> 1) : (c >> 1);
            table[i] = c;
        }
        return table;
    }

    private static void WritePngChunk(Stream dst, ReadOnlySpan<byte> type, ReadOnlySpan<byte> payload)
    {
        Span<byte> lenBuf = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(lenBuf, (uint)payload.Length);
        dst.Write(lenBuf);
        dst.Write(type);
        dst.Write(payload);

        uint crc = 0xFFFFFFFFu;
        foreach (byte b in type) crc = Crc32Table[(crc ^ b) & 0xFF] ^ (crc >> 8);
        foreach (byte b in payload) crc = Crc32Table[(crc ^ b) & 0xFF] ^ (crc >> 8);
        crc ^= 0xFFFFFFFFu;

        Span<byte> crcBuf = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(crcBuf, crc);
        dst.Write(crcBuf);
    }

    private static byte[] ReadAllBytes(ZipArchiveEntry entry, int maxBytes)
    {
        using var stream = entry.Open();
        using var ms = new MemoryStream();
        var buffer = new byte[16384];
        int total = 0;
        while (total < maxBytes)
        {
            int toRead = Math.Min(buffer.Length, maxBytes - total);
            int read = stream.Read(buffer, 0, toRead);
            if (read <= 0) break;
            ms.Write(buffer, 0, read);
            total += read;
        }
        return ms.ToArray();
    }
}
