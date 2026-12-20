using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace KOFFi.Core.Services;

public sealed record CommandResult(int ExitCode, string Stdout, string Stderr);

/// <summary>
/// Throttles high-frequency CLI progress output (\r ticks at 30–60 Hz) to ~20 Hz (50 ms)
/// while guaranteeing diagnostic/error/completion lines are never dropped.
/// </summary>
public sealed class StreamLineThrottle
{
    private readonly long _minIntervalTicks;
    private readonly object _lock = new();
    private long _lastEmitTimestamp;

    public StreamLineThrottle(int minIntervalMs = 50)
    {
        _minIntervalTicks = Math.Max(1, (long)(Stopwatch.Frequency * (minIntervalMs / 1000.0)));
    }

    public bool ShouldEmit(string line)
    {
        if (IsImportantDiagnosticLine(line))
            return true;

        long now = Stopwatch.GetTimestamp();
        lock (_lock)
        {
            if (_lastEmitTimestamp != 0 && (now - _lastEmitTimestamp) < _minIntervalTicks)
                return false;
            _lastEmitTimestamp = now;
            return true;
        }
    }

    private static bool IsImportantDiagnosticLine(string line)
    {
        return line.Contains("100%", StringComparison.Ordinal) ||
               line.Contains("error", StringComparison.OrdinalIgnoreCase) ||
               line.Contains("warn", StringComparison.OrdinalIgnoreCase) ||
               line.Contains("fail", StringComparison.OrdinalIgnoreCase) ||
               line.Contains("fatal", StringComparison.OrdinalIgnoreCase) ||
               line.Contains("exception", StringComparison.OrdinalIgnoreCase) ||
               line.Contains("traceback", StringComparison.OrdinalIgnoreCase) ||
               line.Contains("panic", StringComparison.OrdinalIgnoreCase) ||
               line.Contains("complete", StringComparison.OrdinalIgnoreCase) ||
               line.Contains("done", StringComparison.OrdinalIgnoreCase);
    }
}

public sealed partial class ShellEngine
{
    private const int MaxCapturedBytes = 16 * 1024 * 1024; // 16 MB total capture safety cap
    private const int MaxLineBufferBytes = 64 * 1024;      // 64 KB per-line chunk flush cap

    public static ShellEngine Shared { get; } = new();

    private readonly string[] _searchDirs;

    private sealed class ThreadSafeCaptureBuffer
    {
        private readonly object _lock = new();
        private readonly MemoryStream _ms = new();

        public void Append(byte[] chunk, int count)
        {
            lock (_lock)
            {
                if (_ms.Length >= MaxCapturedBytes) return;
                int allowed = (int)Math.Min(count, MaxCapturedBytes - _ms.Length);
                if (allowed > 0) _ms.Write(chunk, 0, allowed);
            }
        }

        public byte[] Snapshot()
        {
            lock (_lock) return _ms.ToArray();
        }
    }

    public ShellEngine()
    {
        var baseDir = AppContext.BaseDirectory;
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";

        var dirs = new List<string>
        {
            Path.Combine(baseDir, "Helpers"),
            baseDir,
            Path.Combine(home, ".local", "bin"),
            Path.Combine(home, ".cargo", "bin"),
            Path.Combine(localAppData, "KOFFi", "Helpers"),
            Path.Combine(localAppData, "Microsoft", "WinGet", "Links"),
            Path.Combine(home, "scoop", "shims")
        };

        foreach (var entry in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            if (!dirs.Contains(entry, StringComparer.OrdinalIgnoreCase))
            {
                dirs.Add(entry);
            }
        }

        _searchDirs = dirs.ToArray();
    }

    public string FindBinary(string name)
    {
        bool isWindows = RuntimeInformation.IsOSPlatform(OSPlatform.Windows);
        var candidates = isWindows
            ? (name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase)
                ? new[] { name }
                : new[] { name + ".exe", name + ".cmd" })
            : new[] { name };

        foreach (var dir in _searchDirs)
        {
            if (string.IsNullOrWhiteSpace(dir)) continue;
            foreach (var file in candidates)
            {
                try
                {
                    var full = Path.Combine(dir, file);
                    if (File.Exists(full) && new FileInfo(full).Length > 0)
                        return full;
                }
                catch
                {
                    // Ignore malformed PATH entries
                }
            }
        }

        return "";
    }

    public static string StripAnsi(string text)
    {
        if (!text.Contains('\x1B')) return text;
        return AnsiEscapeRegex().Replace(text, "");
    }

    public async Task<CommandResult> RunAsync(
        string executablePath,
        IReadOnlyList<string> args,
        IDictionary<string, string>? envExtra = null,
        byte[]? stdinData = null,
        TimeSpan? timeout = null,
        Action<string>? onLine = null,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(executablePath))
            throw new ArgumentException("Путь к исполняемому файлу пуст.", nameof(executablePath));

        var psi = new ProcessStartInfo
        {
            FileName = executablePath,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            RedirectStandardInput = stdinData is not null,
            CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };

        foreach (var arg in args)
        {
            psi.ArgumentList.Add(arg);
        }

        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var extraPath = string.Join(Path.PathSeparator, new[]
        {
            Path.Combine(AppContext.BaseDirectory, "Helpers"),
            Path.Combine(localAppData, "KOFFi", "Helpers"),
            Path.Combine(home, ".local", "bin"),
            Path.Combine(home, ".cargo", "bin"),
            Environment.GetEnvironmentVariable("PATH") ?? ""
        }.Where(p => !string.IsNullOrWhiteSpace(p)));

        psi.Environment["PATH"] = extraPath;
        psi.Environment["NO_COLOR"] = "1";
        psi.Environment["CLICOLOR"] = "0";
        psi.Environment["TERM"] = "dumb";
        psi.Environment["PYTHONUTF8"] = "1";
        psi.Environment["PYTHONIOENCODING"] = "utf-8";

        if (envExtra is not null)
        {
            foreach (var (k, v) in envExtra)
            {
                psi.Environment[k] = v;
            }
        }

        using var process = new Process { StartInfo = psi };
        var killLock = new object();
        bool processDisposed = false;

        using var timeoutCts = timeout.HasValue && timeout.Value > TimeSpan.Zero
            ? new CancellationTokenSource(timeout.Value)
            : null;
        using var linkedCts = timeoutCts is not null
            ? CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, timeoutCts.Token)
            : CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);

        bool started = process.Start();
        if (!started)
        {
            throw new InvalidOperationException($"Не удалось запустить процесс: {executablePath}");
        }

        void TryKillTree()
        {
            lock (killLock)
            {
                if (processDisposed) return;
                try
                {
                    if (!process.HasExited)
                    {
                        process.Kill(entireProcessTree: true);
                    }
                }
                catch
                {
                    // Process already exited or disposed
                }
            }
        }

        try
        {
            using var killRegistration = linkedCts.Token.Register(TryKillTree);

            var outBuffer = new ThreadSafeCaptureBuffer();
            var errBuffer = new ThreadSafeCaptureBuffer();

            var outTask = ReadStreamWithLinesAsync(process.StandardOutput.BaseStream, outBuffer, onLine);
            var errTask = ReadStreamWithLinesAsync(process.StandardError.BaseStream, errBuffer, onLine);

            if (stdinData is not null)
            {
                try
                {
                    await process.StandardInput.BaseStream.WriteAsync(stdinData, linkedCts.Token).ConfigureAwait(false);
                    await process.StandardInput.BaseStream.FlushAsync(linkedCts.Token).ConfigureAwait(false);
                }
                catch
                {
                    // Process might close stdin early
                }
                finally
                {
                    try { process.StandardInput.Close(); } catch { }
                }
            }

            try
            {
                await process.WaitForExitAsync(linkedCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                TryKillTree();
                // Bounded 500ms pipe drain so inherited grandchild pipe handles never hang cancellation
                var abortedDrain = Task.WhenAll(IgnoreExceptions(outTask), IgnoreExceptions(errTask));
                await Task.WhenAny(abortedDrain, Task.Delay(500)).ConfigureAwait(false);

                if (cancellationToken.IsCancellationRequested)
                {
                    throw new OperationCanceledException(cancellationToken);
                }
                throw new TimeoutException("Превышено время ожидания операции");
            }

            // Bounded 2000ms post-exit pipe drain so background daemons inheriting stdout/stderr never deadlock RunAsync
            var drainTask = Task.WhenAll(IgnoreExceptions(outTask), IgnoreExceptions(errTask));
            await Task.WhenAny(drainTask, Task.Delay(2000)).ConfigureAwait(false);

            if (cancellationToken.IsCancellationRequested)
            {
                throw new OperationCanceledException(cancellationToken);
            }
            if (timeoutCts?.IsCancellationRequested == true)
            {
                throw new TimeoutException("Превышено время ожидания операции");
            }

            var finalOut = StripAnsi(Encoding.UTF8.GetString(outBuffer.Snapshot()));
            var finalErr = StripAnsi(Encoding.UTF8.GetString(errBuffer.Snapshot()));
            return new CommandResult(process.ExitCode, finalOut, finalErr);
        }
        finally
        {
            lock (killLock)
            {
                processDisposed = true;
            }
            try { process.StandardOutput.Close(); } catch { }
            try { process.StandardError.Close(); } catch { }
        }
    }

    private async Task ReadStreamWithLinesAsync(Stream stream, ThreadSafeCaptureBuffer fullCapture, Action<string>? onLine)
    {
        var chunk = new byte[4096];
        var lineBuffer = new List<byte>(256);

        try
        {
            while (true)
            {
                int read = await stream.ReadAsync(chunk).ConfigureAwait(false);
                if (read <= 0) break;

                fullCapture.Append(chunk, read);

                if (onLine is null) continue;

                for (int i = 0; i < read; i++)
                {
                    byte b = chunk[i];
                    if (b is 0x0A or 0x0D)
                    {
                        if (lineBuffer.Count > 0)
                        {
                            EmitLine(lineBuffer, onLine);
                            lineBuffer.Clear();
                        }
                    }
                    else
                    {
                        lineBuffer.Add(b);
                        if (lineBuffer.Count >= MaxLineBufferBytes)
                        {
                            EmitLine(lineBuffer, onLine);
                            lineBuffer.Clear();
                        }
                    }
                }
            }
        }
        catch
        {
            // Stream closed on timeout or process exit
        }

        if (onLine is not null && lineBuffer.Count > 0)
        {
            EmitLine(lineBuffer, onLine);
        }
    }

    private static void EmitLine(List<byte> lineBuffer, Action<string> onLine)
    {
        var text = StripAnsi(Encoding.UTF8.GetString(CollectionsMarshal.AsSpan(lineBuffer))).Trim();
        if (!string.IsNullOrEmpty(text))
        {
            try { onLine(text); } catch { }
        }
    }

    private static async Task IgnoreExceptions(Task t)
    {
        try { await t.ConfigureAwait(false); } catch { }
    }

    [GeneratedRegex(@"\x1B\[[0-?]*[ -/]*[@-~]")]
    private static partial Regex AnsiEscapeRegex();
}
