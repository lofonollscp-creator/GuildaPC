// SPDX-License-Identifier: GPL-3.0-or-later
// The ISO build job of iso.rebuild: one at a time, in the background, with a status and a cancel. What the job
// does (copy the ISO, run the builder) is the host's; this class keeps the state and the log tail.

namespace Guilda.PrivSvc.Core;

/// <summary>Given to the job: where to report progress and the token that says it was cancelled.</summary>
public sealed class BuildProgress
{
    private readonly BuildJobs _owner;

    internal BuildProgress(BuildJobs owner, CancellationToken token)
    {
        _owner = owner;
        Token = token;
    }

    public CancellationToken Token { get; }

    public void Stage(string stage) => _owner.Update(s => s with { Stage = stage });

    public void Log(string line) => _owner.AddLog(line);

    public void Output(string iso) => _owner.Update(s => s with { OutputIso = iso });
}

public sealed class BuildJobs : IBuildBackend, IDisposable
{
    public const int LogLines = 40;

    private readonly Action<BuildRequest, BuildProgress> _run;
    private readonly IClock _clock;
    private readonly Lock _gate = new();
    private readonly LinkedList<string> _log = new();
    private BuildStatus _status = new(BuildState.Idle);
    private CancellationTokenSource? _cts;
    private Task? _task;

    public BuildJobs(Action<BuildRequest, BuildProgress> run, IClock clock)
    {
        _run = run ?? throw new ArgumentNullException(nameof(run));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
    }

    public BuildStatus Status()
    {
        lock (_gate)
        {
            return _status with { Log = [.. _log] };
        }
    }

    public void Start(BuildRequest request, string summary)
    {
        ArgumentNullException.ThrowIfNull(request);
        lock (_gate)
        {
            if (_status.State == BuildState.Running)
            {
                throw new PrivSvcException(ErrorCode.Conflict, "an ISO build is already running");
            }
            _cts?.Dispose();
            _cts = new CancellationTokenSource();
            _log.Clear();
            _status = new BuildStatus(BuildState.Running, request.Id, summary, "starting", StartedAt: _clock.Now);
            var progress = new BuildProgress(this, _cts.Token);
            _task = Task.Run(() => Run(request, progress));
        }
    }

    public bool Cancel()
    {
        lock (_gate)
        {
            if (_status.State != BuildState.Running || _cts is null)
            {
                return false;
            }
            _cts.Cancel();
            _status = _status with { Message = "cancelling…" };
            return true;
        }
    }

    /// <summary>Waits for the current job (tests and service shutdown).</summary>
    public bool Wait(TimeSpan timeout)
    {
        Task? task;
        lock (_gate)
        {
            task = _task;
        }
        return task is null || task.Wait(timeout);
    }

    internal void Update(Func<BuildStatus, BuildStatus> change)
    {
        lock (_gate)
        {
            _status = change(_status);
        }
    }

    internal void AddLog(string line)
    {
        lock (_gate)
        {
            _log.AddLast(line.Length <= 400 ? line : line[..400] + "…");
            while (_log.Count > LogLines)
            {
                _log.RemoveFirst();
            }
        }
    }

    private void Run(BuildRequest request, BuildProgress progress)
    {
        BuildState state;
        string message;
        try
        {
            _run(request, progress);
            progress.Token.ThrowIfCancellationRequested();
            state = BuildState.Succeeded;
            message = "done";
        }
        catch (OperationCanceledException)
        {
            state = BuildState.Cancelled;
            message = "cancelled";
        }
#pragma warning disable CA1031 // the job's failure is its result, reported in the status
        catch (Exception ex) when (ex is not OutOfMemoryException)
#pragma warning restore CA1031
        {
            state = progress.Token.IsCancellationRequested ? BuildState.Cancelled : BuildState.Failed;
            message = ex.Message;
        }
        Update(s => s with { State = state, Message = message, FinishedAt = _clock.Now });
    }

    public void Dispose()
    {
        _cts?.Cancel();
        Wait(TimeSpan.FromSeconds(30));
        _cts?.Dispose();
    }
}
