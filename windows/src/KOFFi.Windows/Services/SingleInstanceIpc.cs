using System.IO;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;

namespace KOFFi.Windows.Services;

/// <summary>
/// Per-user single-instance guard + ACL-restricted Named Pipe IPC so double-clicking an .ipa file in Windows Explorer
/// forwards the file path safely to the already-running KOFFi window instead of opening a second copy.
/// </summary>
public sealed class SingleInstanceIpc : IDisposable
{
    private const int MaxPayloadChars = 4096;

    private static readonly string UserScopeTag = ResolveUserScopeTag();
    private static readonly string MutexName = $@"Local\KOFFi.Windows.SingleInstance.{UserScopeTag}";
    private static readonly string PipeName = $"KOFFi.Windows.IpaForwardPipe.{UserScopeTag}";

    private Mutex? _mutex;
    private CancellationTokenSource? _serverCts;

    private static string ResolveUserScopeTag()
    {
        try
        {
            var sid = WindowsIdentity.GetCurrent().User?.Value;
            if (!string.IsNullOrWhiteSpace(sid)) return sid;
        }
        catch { }
        return Environment.UserName;
    }

    public bool TryAcquirePrimaryInstance()
    {
        _mutex = new Mutex(true, MutexName, out bool createdNew);
        if (!createdNew)
        {
            _mutex.Dispose();
            _mutex = null;
        }
        return createdNew;
    }

    public static void ForwardArgsToPrimaryInstance(string[] args)
    {
        try
        {
            using var client = new NamedPipeClientStream(".", PipeName, PipeDirection.Out);
            client.Connect(1500);
            var candidate = args.FirstOrDefault(a =>
                !a.StartsWith('-') &&
                a.Length <= MaxPayloadChars &&
                a.EndsWith(".ipa", StringComparison.OrdinalIgnoreCase));
            var payload = candidate ?? "ACTIVATE";
            var bytes = Encoding.UTF8.GetBytes(payload);
            client.Write(bytes, 0, bytes.Length);
            client.Flush();
        }
        catch { }
    }

    public void StartListening(Action<string?> onIncomingIpaOrActivate)
    {
        _serverCts = new CancellationTokenSource();
        var token = _serverCts.Token;

        _ = Task.Run(async () =>
        {
            var charBuffer = new char[MaxPayloadChars];
            while (!token.IsCancellationRequested)
            {
                try
                {
                    await using var server = CreateCurrentUserPipeServer();
                    await server.WaitForConnectionAsync(token).ConfigureAwait(false);

                    using var reader = new StreamReader(server, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, bufferSize: 4096, leaveOpen: true);
                    int totalRead = 0;
                    while (totalRead < charBuffer.Length)
                    {
                        int r = await reader.ReadAsync(charBuffer.AsMemory(totalRead, charBuffer.Length - totalRead), token).ConfigureAwait(false);
                        if (r <= 0) break;
                        totalRead += r;
                    }

                    var msg = new string(charBuffer, 0, totalRead).Trim();
                    if (string.IsNullOrEmpty(msg) || string.Equals(msg, "ACTIVATE", StringComparison.Ordinal))
                    {
                        onIncomingIpaOrActivate(null);
                    }
                    else if (!msg.StartsWith('-') &&
                             string.Equals(Path.GetExtension(msg), ".ipa", StringComparison.OrdinalIgnoreCase) &&
                             File.Exists(msg))
                    {
                        onIncomingIpaOrActivate(msg);
                    }
                }
                catch (OperationCanceledException)
                {
                    break;
                }
                catch
                {
                    await Task.Delay(250, token).ConfigureAwait(false);
                }
            }
        }, token);
    }

    private static NamedPipeServerStream CreateCurrentUserPipeServer()
    {
        try
        {
            var currentSid = WindowsIdentity.GetCurrent().User;
            if (currentSid is not null)
            {
                var security = new PipeSecurity();
                security.AddAccessRule(new PipeAccessRule(currentSid, PipeAccessRights.FullControl, AccessControlType.Allow));
                return NamedPipeServerStreamAcl.Create(
                    PipeName,
                    PipeDirection.In,
                    maxNumberOfServerInstances: 1,
                    PipeTransmissionMode.Byte,
                    PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly,
                    inBufferSize: 4096,
                    outBufferSize: 0,
                    security);
            }
        }
        catch
        {
            // Fallback to CurrentUserOnly pipe option if custom PipeSecurity fails
        }

        return new NamedPipeServerStream(
            PipeName,
            PipeDirection.In,
            maxNumberOfServerInstances: 1,
            PipeTransmissionMode.Byte,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
    }

    public void Dispose()
    {
        _serverCts?.Cancel();
        _serverCts?.Dispose();
        _serverCts = null;
        try { _mutex?.ReleaseMutex(); } catch { }
        _mutex?.Dispose();
        _mutex = null;
    }
}
