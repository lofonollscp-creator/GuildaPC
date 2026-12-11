// SPDX-License-Identifier: GPL-3.0-or-later
using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using Guilda.Ui.Client;
using static Guilda.Ui.Shell.NativeMethods;

namespace Guilda.Ui.Shell;

/// <summary>Starts the user's guilda-core daemon, connects to its pipe and keeps both alive (owner's choice:
/// the tray owns the daemon). Before trusting a pipe it checks who serves it: a process running as this
/// user and, when this shell started the daemon, that very process.</summary>
internal sealed class DaemonHost : IAsyncDisposable
{
    private readonly RestartPolicy _policy = new();
    private readonly CancellationTokenSource _stop = new();
    private readonly string _sid = WindowsIdentity.GetCurrent().User?.Value
                                   ?? throw new InvalidOperationException("no user SID");
    private readonly string _dataFolder = Path.Join(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GuildaOS");
    private Process? _process;
    private CoreClient? _client;
    private Task? _loop;

    /// <summary>A new connection, already initialized (raised on a worker thread).</summary>
    public event Action<CoreClient, InitializeResult>? Connected;

    /// <summary>Something the user should know (raised on a worker thread); true when it gave up.</summary>
    public event Action<string, bool>? Problem;

    public CoreClient? Client => _client;

    public void Start() => _loop ??= Task.Run(() => RunAsync(_stop.Token));

    private async Task RunAsync(CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            string? failure = null;
            try
            {
                await RunOnceAsync(stop).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (stop.IsCancellationRequested)
            {
                return;
            }
            catch (Exception exc) when (exc is IOException or TimeoutException or UnauthorizedAccessException
                                               or InvalidOperationException or RpcException or System.ComponentModel.Win32Exception)
            {
                failure = exc.Message;
            }
            if (stop.IsCancellationRequested)
            {
                return;
            }
            var delay = _policy.OnExit(DateTimeOffset.UtcNow);
            if (delay is null)
            {
                Problem?.Invoke($"guilda-core keeps stopping{(failure is null ? "" : $" ({failure})")}. "
                                + $"See {Path.Join(_dataFolder, "logs", "guilda-core.log")}.", true);
                return;
            }
            Problem?.Invoke($"guilda-core stopped{(failure is null ? "" : $": {failure}")}; restarting…", false);
            await Task.Delay(delay.Value, stop).ConfigureAwait(false);
        }
    }

    private async Task RunOnceAsync(CancellationToken stop)
    {
        var pipeName = CoreProcess.PipeName(_sid);
        if (_process is { HasExited: true })
        {
            _process.Dispose();
            _process = null;
        }
        // A daemon may already be running (ours, or one left by a shell that crashed): use it if it is
        // this user's.
        var pipe = await TryConnectAsync(pipeName, TimeSpan.Zero, stop).ConfigureAwait(false);
        if (pipe is null)
        {
            if (_process is not null)
            {
                _process.Kill(); // alive but not serving: start afresh
                _process.Dispose();
            }
            _process = Launch();
            pipe = await TryConnectAsync(pipeName, TimeSpan.FromSeconds(20), stop).ConfigureAwait(false)
                   ?? throw new TimeoutException("guilda-core did not open its pipe in time");
        }
        CheckServer(pipe, _process);
        var connection = new RpcConnection(pipe);
        var closed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        connection.Closed += _ => closed.TrySetResult();
        var client = new CoreClient(connection);
        client.Start();
        var info = await client.InitializeAsync(new ClientInfo("guilda-shell", typeof(DaemonHost).Assembly.GetName().Version?.ToString() ?? "0"), stop)
            .ConfigureAwait(false);
        _client = client;
        _policy.Reset();
        Connected?.Invoke(client, info);
        await closed.Task.WaitAsync(stop).ConfigureAwait(false);
        await connection.DisposeAsync().ConfigureAwait(false);
        _client = null;
    }

    private Process Launch()
    {
        var python = CoreProcess.FindPython(Environment.GetEnvironmentVariable, File.Exists)
            ?? throw new InvalidOperationException(
                $"No Python with guilda-core found: set {CoreProcess.PythonVariable} to its pythonw.exe "
                + "(see docs/user/en/chat-window.md).");
        Directory.CreateDirectory(Path.Join(_dataFolder, "logs"));
        var start = new ProcessStartInfo(python)
        {
            // A folder only this user writes, so nothing planted in the current folder is picked up.
            WorkingDirectory = _dataFolder,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardError = true,
        };
        foreach (var arg in CoreProcess.Arguments)
        {
            start.ArgumentList.Add(arg);
        }
        var process = Process.Start(start) ?? throw new InvalidOperationException("could not start guilda-core");
        var log = new StreamWriter(Path.Join(_dataFolder, "logs", "guilda-core.log"), append: true) { AutoFlush = true };
        process.ErrorDataReceived += (_, e) =>
        {
            if (e.Data is not null)
            {
                lock (log)
                {
                    log.WriteLine(e.Data);
                }
            }
        };
        process.Exited += (_, _) =>
        {
            lock (log)
            {
                log.Dispose();
            }
        };
        process.EnableRaisingEvents = true;
        process.BeginErrorReadLine();
        return process;
    }

    private static async Task<NamedPipeClientStream?> TryConnectAsync(string name, TimeSpan patience, CancellationToken stop)
    {
        var deadline = DateTimeOffset.UtcNow + patience;
        while (true)
        {
            var pipe = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
            try
            {
                await pipe.ConnectAsync(TimeSpan.FromMilliseconds(200), stop).ConfigureAwait(false);
                return pipe;
            }
            catch (TimeoutException)
            {
                await pipe.DisposeAsync().ConfigureAwait(false);
            }
            if (DateTimeOffset.UtcNow >= deadline)
            {
                return null;
            }
            await Task.Delay(200, stop).ConfigureAwait(false);
        }
    }

    /// <summary>Refuse a pipe served by another user (squatting), or by another process than the one started.</summary>
    private void CheckServer(NamedPipeClientStream pipe, Process? started)
    {
        if (!GetNamedPipeServerProcessId(pipe.SafePipeHandle.DangerousGetHandle(), out var serverId))
        {
            throw new IOException($"cannot tell who serves the pipe ({Marshal.GetLastPInvokeError()})");
        }
        if (started is not null && started.Id != serverId)
        {
            pipe.Dispose();
            throw new UnauthorizedAccessException($"the pipe is served by process {serverId}, not by the guilda-core started");
        }
        if (OwnerSid(serverId) != _sid)
        {
            pipe.Dispose();
            throw new UnauthorizedAccessException($"the pipe is served by process {serverId}, which runs as another user");
        }
    }

    private static string? OwnerSid(uint processId)
    {
        var process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, processId);
        if (process == 0)
        {
            return null;
        }
        try
        {
            if (!OpenProcessToken(process, TOKEN_QUERY, out var token))
            {
                return null;
            }
            try
            {
                using var identity = new WindowsIdentity(token);
                return identity.User?.Value;
            }
            finally
            {
                CloseHandle(token);
            }
        }
        finally
        {
            CloseHandle(process);
        }
    }

    /// <summary>Ask the daemon to stop, then make sure it did.</summary>
    public async ValueTask DisposeAsync()
    {
        if (_client is { } client)
        {
            try
            {
                await client.ShutdownAsync().WaitAsync(TimeSpan.FromSeconds(3)).ConfigureAwait(false);
            }
            catch (Exception exc) when (exc is IOException or TimeoutException or RpcException)
            {
                // Stopped already, or stuck: handled below.
            }
        }
        await _stop.CancelAsync().ConfigureAwait(false);
        if (_loop is not null)
        {
            // Wait up to 3 s for the loop, ignoring how it ends; no timer is left running (CA2027).
            await _loop.WaitAsync(TimeSpan.FromSeconds(3)).ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
        }
        if (_process is { HasExited: false } process)
        {
            if (!process.WaitForExit(TimeSpan.FromSeconds(3)))
            {
                process.Kill();
            }
        }
        _process?.Dispose();
        _stop.Dispose();
    }
}
