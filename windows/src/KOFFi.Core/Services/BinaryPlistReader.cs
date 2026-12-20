using System.Buffers.Binary;
using System.Globalization;
using System.Text;
using System.Xml.Linq;

namespace KOFFi.Core.Services;

/// <summary>
/// Hardened pure C# Apple Property List (binary bplist00 & XML) reader for Info.plist and iTunesMetadata.plist.
/// Immune to 32-bit length overflows, cycle loops, DAG billion-laughs expansion bombs, and XXE/entity bombs.
/// </summary>
public static class BinaryPlistReader
{
    private const int MaxBinaryObjects = 250_000;
    private const int MaxEvaluatedNodeBudget = 60_000;
    private const int MaxRecursionDepth = 64;

    private static readonly byte[] Magic = "bplist00"u8.ToArray();
    private static readonly DateTimeOffset AppleEpoch = new(2001, 1, 1, 0, 0, 0, TimeSpan.Zero);

    public static Dictionary<string, object?> ReadDictionary(byte[] data)
    {
        var obj = Read(data);
        return obj as Dictionary<string, object?> ?? new Dictionary<string, object?>(StringComparer.Ordinal);
    }

    public static object? Read(byte[] data)
    {
        if (data is null || data.Length == 0) return null;
        if (data.Length >= 8 && data.AsSpan(0, 8).SequenceEqual(Magic))
        {
            return ReadBinary(data);
        }

        return ReadXml(data);
    }

    private static object? ReadBinary(byte[] data)
    {
        try
        {
            if (data.Length < 40) return null;

            int trailerOffset = data.Length - 32;
            byte offsetIntSize = data[trailerOffset + 6];
            byte objectRefSize = data[trailerOffset + 7];
            long numObjects = BinaryPrimitives.ReadInt64BigEndian(data.AsSpan(trailerOffset + 8, 8));
            long topObject = BinaryPrimitives.ReadInt64BigEndian(data.AsSpan(trailerOffset + 16, 8));
            long offsetTableOffset = BinaryPrimitives.ReadInt64BigEndian(data.AsSpan(trailerOffset + 24, 8));

            if (offsetIntSize is < 1 or > 8 || objectRefSize is < 1 or > 8) return null;
            if (numObjects <= 0 || numObjects > MaxBinaryObjects) return null;
            if (topObject < 0 || topObject >= numObjects) return null;
            if (offsetTableOffset < 8 || offsetTableOffset > trailerOffset) return null;
            if (numObjects * offsetIntSize > trailerOffset - offsetTableOffset) return null;

            var offsets = new long[numObjects];
            for (long i = 0; i < numObjects; i++)
            {
                long entryPos = offsetTableOffset + i * offsetIntSize;
                offsets[i] = ReadSizedUnsignedBigEndian(data, (int)entryPos, offsetIntSize);
            }

            var visited = new HashSet<long>();
            int remainingBudget = MaxEvaluatedNodeBudget;
            return ReadObject(data, offsets, objectRefSize, topObject, visited, 0, ref remainingBudget);
        }
        catch
        {
            return null;
        }
    }

    private static object? ReadObject(
        byte[] data,
        long[] offsets,
        int refSize,
        long index,
        HashSet<long> visited,
        int depth,
        ref int remainingBudget)
    {
        if (depth > MaxRecursionDepth || index < 0 || index >= offsets.Length) return null;
        if (--remainingBudget <= 0) return null;

        long rawPos = offsets[index];
        if (rawPos < 8 || rawPos >= data.Length) return null;
        int pos = (int)rawPos;

        byte marker = data[pos];
        int type = (marker & 0xF0) >> 4;
        int info = marker & 0x0F;

        switch (type)
        {
            case 0x0:
                return info switch
                {
                    0x08 => false,
                    0x09 => true,
                    _ => null
                };
            case 0x1: // integer
            {
                if (info > 4) return null; // max 16-byte integer (1 << 4)
                int byteLen = 1 << info;
                if ((long)pos + 1 + byteLen > data.Length) return null;
                if (byteLen == 16)
                {
                    return BinaryPrimitives.ReadInt64BigEndian(data.AsSpan(pos + 9, 8));
                }
                if (byteLen == 8)
                {
                    return BinaryPrimitives.ReadInt64BigEndian(data.AsSpan(pos + 1, 8));
                }
                return ReadSizedUnsignedBigEndian(data, pos + 1, byteLen);
            }
            case 0x2: // real
            {
                if (info is not (2 or 3)) return null;
                int byteLen = 1 << info;
                if ((long)pos + 1 + byteLen > data.Length) return null;
                if (byteLen == 4) return (double)BinaryPrimitives.ReadSingleBigEndian(data.AsSpan(pos + 1, 4));
                return BinaryPrimitives.ReadDoubleBigEndian(data.AsSpan(pos + 1, 8));
            }
            case 0x3: // date
            {
                if ((long)pos + 9 > data.Length) return null;
                double secs = BinaryPrimitives.ReadDoubleBigEndian(data.AsSpan(pos + 1, 8));
                if (!double.IsFinite(secs) || Math.Abs(secs) > 3.15e11) return null;
                return AppleEpoch.AddSeconds(secs);
            }
            case 0x4: // data
            {
                var (len, dataPos) = ReadLength(data, pos, info);
                if (len < 0 || (long)dataPos + len > data.Length) return null;
                return data.AsSpan(dataPos, len).ToArray();
            }
            case 0x5: // ASCII string
            {
                var (len, dataPos) = ReadLength(data, pos, info);
                if (len < 0 || (long)dataPos + len > data.Length) return null;
                return Encoding.ASCII.GetString(data, dataPos, len);
            }
            case 0x6: // UTF-16BE string
            {
                var (charLen, dataPos) = ReadLength(data, pos, info);
                if (charLen < 0) return null;
                long byteLen = (long)charLen * 2L;
                if (byteLen > data.Length || (long)dataPos + byteLen > data.Length) return null;
                return Encoding.BigEndianUnicode.GetString(data, dataPos, (int)byteLen);
            }
            case 0x8: // UID
            {
                int byteLen = info + 1;
                if (byteLen > 8 || (long)pos + 1 + byteLen > data.Length) return null;
                return ReadSizedUnsignedBigEndian(data, pos + 1, byteLen);
            }
            case 0xA: // array
            case 0xC: // set
            {
                var (count, dataPos) = ReadLength(data, pos, info);
                if (count < 0 || count > remainingBudget || (long)dataPos + (long)count * refSize > data.Length)
                    return null;
                if (!visited.Add(index)) return null;
                try
                {
                    var list = new List<object?>(Math.Min(count, 1024));
                    for (int i = 0; i < count; i++)
                    {
                        if (remainingBudget <= 0) return null;
                        long itemRef = ReadSizedUnsignedBigEndian(data, dataPos + i * refSize, refSize);
                        list.Add(ReadObject(data, offsets, refSize, itemRef, visited, depth + 1, ref remainingBudget));
                    }
                    return list;
                }
                finally
                {
                    visited.Remove(index);
                }
            }
            case 0xD: // dictionary
            {
                var (count, dataPos) = ReadLength(data, pos, info);
                if (count < 0 || count > remainingBudget || (long)dataPos + (long)count * 2L * refSize > data.Length)
                    return null;
                if (!visited.Add(index)) return null;
                try
                {
                    var dict = new Dictionary<string, object?>(Math.Min(count, 1024), StringComparer.Ordinal);
                    int valBase = dataPos + count * refSize;
                    for (int i = 0; i < count; i++)
                    {
                        if (remainingBudget <= 0) return null;
                        long keyRef = ReadSizedUnsignedBigEndian(data, dataPos + i * refSize, refSize);
                        long valRef = ReadSizedUnsignedBigEndian(data, valBase + i * refSize, refSize);
                        var k = ReadObject(data, offsets, refSize, keyRef, visited, depth + 1, ref remainingBudget)?.ToString();
                        if (k is not null)
                        {
                            dict[k] = ReadObject(data, offsets, refSize, valRef, visited, depth + 1, ref remainingBudget);
                        }
                    }
                    return dict;
                }
                finally
                {
                    visited.Remove(index);
                }
            }
            default:
                return null;
        }
    }

    private static (int Length, int DataOffset) ReadLength(byte[] data, int markerPos, int info)
    {
        if (info != 0x0F) return (info, markerPos + 1);
        int intPos = markerPos + 1;
        if (intPos >= data.Length) return (-1, intPos);
        byte intMarker = data[intPos];
        if ((intMarker & 0xF0) != 0x10) return (-1, intPos);
        int shift = intMarker & 0x0F;
        if (shift > 3) return (-1, intPos); // length field at most 8 bytes
        int byteLen = 1 << shift;
        if ((long)intPos + 1 + byteLen > data.Length) return (-1, intPos);
        long len = ReadSizedUnsignedBigEndian(data, intPos + 1, byteLen);
        return len >= 0 && len <= data.Length ? ((int)len, intPos + 1 + byteLen) : (-1, intPos);
    }

    private static long ReadSizedUnsignedBigEndian(byte[] data, int offset, int size)
    {
        ulong result = 0;
        for (int i = 0; i < size; i++)
        {
            result = (result << 8) | data[offset + i];
        }
        return result <= long.MaxValue ? (long)result : -1L;
    }

    private static object? ReadXml(byte[] data)
    {
        try
        {
            using var ms = new MemoryStream(data);
            var settings = new System.Xml.XmlReaderSettings
            {
                DtdProcessing = System.Xml.DtdProcessing.Ignore,
                XmlResolver = null,
                MaxCharactersFromEntities = 1024,
                MaxCharactersInDocument = 8 * 1024 * 1024
            };
            using var xr = System.Xml.XmlReader.Create(ms, settings);
            var doc = XDocument.Load(xr);
            var root = doc.Root?.Elements().FirstOrDefault();
            return root is null ? null : ParseXmlNode(root, 0);
        }
        catch
        {
            return null;
        }
    }

    private static object? ParseXmlNode(XElement el, int depth)
    {
        if (depth > MaxRecursionDepth) return null;
        return el.Name.LocalName switch
        {
            "dict" => ParseXmlDict(el, depth + 1),
            "array" => el.Elements().Select(c => ParseXmlNode(c, depth + 1)).ToList(),
            "string" => el.Value,
            "integer" => long.TryParse(el.Value.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out var i) ? i : 0L,
            "real" => double.TryParse(el.Value.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out var d) ? d : 0.0,
            "true" => true,
            "false" => false,
            "date" => DateTimeOffset.TryParse(el.Value.Trim(), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var dt) ? dt : null,
            "data" => TryDecodeBase64(el.Value),
            _ => el.Value
        };
    }

    private static byte[] TryDecodeBase64(string raw)
    {
        try { return Convert.FromBase64String(raw.Trim()); }
        catch { return []; }
    }

    private static Dictionary<string, object?> ParseXmlDict(XElement dictEl, int depth)
    {
        var dict = new Dictionary<string, object?>(StringComparer.Ordinal);
        var children = dictEl.Elements().ToList();
        for (int i = 0; i + 1 < children.Count; i += 2)
        {
            if (children[i].Name.LocalName == "key")
            {
                dict[children[i].Value] = ParseXmlNode(children[i + 1], depth);
            }
        }
        return dict;
    }

    public static string GetString(Dictionary<string, object?> dict, string key)
    {
        if (!dict.TryGetValue(key, out var val) || val is null) return "";
        return val switch
        {
            string s => s.Trim(),
            IFormattable f => f.ToString(null, CultureInfo.InvariantCulture).Trim(),
            _ => val.ToString()?.Trim() ?? ""
        };
    }
}
