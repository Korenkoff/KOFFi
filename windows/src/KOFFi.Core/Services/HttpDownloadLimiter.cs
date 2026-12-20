namespace KOFFi.Core.Services;

/// <summary>
/// Enforces HTTPS-only requests and strict streaming response size limits (preventing OOM / memory-exhaustion DoS
/// from oversized or malicious mirror responses).
/// </summary>
public static class HttpDownloadLimiter
{
    public static async Task<byte[]?> FetchHttpsBytesAsync(
        HttpClient client,
        string urlString,
        int maxBytes,
        string? userAgent = null,
        CancellationToken ct = default)
    {
        if (!Uri.TryCreate(urlString, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps)
            return null;

        using var req = new HttpRequestMessage(HttpMethod.Get, uri);
        if (!string.IsNullOrEmpty(userAgent))
        {
            req.Headers.TryAddWithoutValidation("User-Agent", userAgent);
        }

        using var resp = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
        if (!resp.IsSuccessStatusCode)
            return null;

        return await ReadLimitedBytesAsync(resp.Content, maxBytes, ct).ConfigureAwait(false);
    }

    public static async Task<byte[]?> ReadLimitedBytesAsync(
        HttpContent content,
        int maxBytes,
        CancellationToken ct = default)
    {
        var declaredLen = content.Headers.ContentLength;
        if (declaredLen.HasValue && (declaredLen.Value <= 0 || declaredLen.Value > maxBytes))
            return null;

        await using var stream = await content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        int initialCap = declaredLen.HasValue ? (int)Math.Min(declaredLen.Value, 256 * 1024) : 16 * 1024;
        using var ms = new MemoryStream(initialCap);
        var buffer = new byte[16 * 1024];
        int total = 0;

        while (true)
        {
            int read = await stream.ReadAsync(buffer, ct).ConfigureAwait(false);
            if (read <= 0) break;
            total += read;
            if (total > maxBytes)
                return null;
            ms.Write(buffer, 0, read);
        }

        return total > 0 ? ms.ToArray() : null;
    }
}
