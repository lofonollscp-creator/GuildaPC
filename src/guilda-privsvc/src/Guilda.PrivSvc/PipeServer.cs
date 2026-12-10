// SPDX-License-Identifier: GPL-3.0-or-later
// The named pipe \\.\pipe\GuildaPrivSvc. Who may connect is decided twice: by the pipe's DACL (local members
// of GuildaUsers, never the network) and again here from the caller's own token. The caller's identity
// always comes from the token, never from the request.

using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using Guilda.PrivSvc.Core;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

namespace Guilda.PrivSvc;

internal sealed partial class PipeServer(Engine engine, ILogger<PipeServer> log) : BackgroundService
{
    public const string UsersGroup = "GuildaUsers";
    private const int MaxConnections = 6;
    private static readonly TimeSpan ReadTimeout = TimeSpan.FromSeconds(60);
    private static readonly SecurityIdentifier Network = new(WellKnownSidType.NetworkSid, null);
    private static readonly SecurityIdentifier LocalSystem = new(WellKnownSidType.LocalSystemSid, null);
    private static readonly SecurityIdentifier Administrators = new(WellKnownSidType.BuiltinAdministratorsSid, null);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var slots = new SemaphoreSlim(MaxConnections);
        // The first instance is created with FirstPipeInstance, so the service fails rather than serve a pipe
        // somebody else created first; from then on an instance always exists, and the DACL does not let
        // clients create instances of their own.
        var listening = Create(first: true);
        try
        {
            while (!stoppingToken.IsCancellationRequested)
            {
                await slots.WaitAsync(stoppingToken).ConfigureAwait(false);
                await listening.WaitForConnectionAsync(stoppingToken).ConfigureAwait(false);
                var connected = listening;
                listening = Create(first: false);
                _ = Task.Run(async () =>
                {
                    try
                    {
                        await ServeAsync(connected, stoppingToken).ConfigureAwait(false);
                    }
                    finally
                    {
                        await connected.DisposeAsync().ConfigureAwait(false);
                        slots.Release();
                    }
                }, stoppingToken);
            }
        }
        catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
        {
            // service stopping
        }
        finally
        {
            await listening.DisposeAsync().ConfigureAwait(false);
        }
    }

    private static NamedPipeServerStream Create(bool first)
    {
        var security = new PipeSecurity();
        security.AddAccessRule(new PipeAccessRule(Network, PipeAccessRights.FullControl, AccessControlType.Deny));
        security.AddAccessRule(new PipeAccessRule(LocalSystem, PipeAccessRights.FullControl, AccessControlType.Allow));
        var clientRights = PipeAccessRights.ReadWrite | PipeAccessRights.Synchronize;
        security.AddAccessRule(new PipeAccessRule(Administrators, clientRights, AccessControlType.Allow));
        if (GuildaUsersSid() is { } users)
        {
            security.AddAccessRule(new PipeAccessRule(users, clientRights, AccessControlType.Allow));
        }
        var options = PipeOptions.Asynchronous | PipeOptions.WriteThrough | (first ? PipeOptions.FirstPipeInstance : PipeOptions.None);
        return NamedPipeServerStreamAcl.Create(Protocol.PipeName, PipeDirection.InOut, MaxConnections + 1,
            PipeTransmissionMode.Byte, options, Protocol.MaxMessageBytes, Protocol.MaxMessageBytes, security);
    }

    private static SecurityIdentifier? GuildaUsersSid()
    {
        try
        {
            return (SecurityIdentifier)new NTAccount(UsersGroup).Translate(typeof(SecurityIdentifier));
        }
        catch (IdentityNotMappedException)
        {
            return null; // not installed properly: nobody but SYSTEM and administrators reach the pipe, and they are refused below
        }
    }

    private async Task ServeAsync(NamedPipeServerStream pipe, CancellationToken stoppingToken)
    {
        ClientInfo? client;
        string refusal;
        try
        {
            (client, refusal) = Identify(pipe);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            LogIdentifyFailed(log, ex.Message);
            return;
        }
        try
        {
            while (!stoppingToken.IsCancellationRequested)
            {
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stoppingToken);
                timeout.CancelAfter(ReadTimeout);
                byte[]? body;
                try
                {
                    body = await Protocol.ReadFrameAsync(pipe, timeout.Token).ConfigureAwait(false);
                }
                catch (PrivSvcException ex)
                {
                    await ReplyAsync(pipe, Engine.Error("", ex.Code, ex.Message), stoppingToken).ConfigureAwait(false);
                    return;
                }
                if (body is null)
                {
                    return;
                }
                Response response;
                if (client is null)
                {
                    response = Engine.Error("", ErrorCode.Unauthorized, refusal);
                }
                else
                {
                    try
                    {
                        var request = Protocol.ParseRequest(body);
                        // Consent dialogs block; run the engine off the I/O thread.
                        response = await Task.Run(() => engine.Handle(request, client), stoppingToken).ConfigureAwait(false);
                    }
                    catch (PrivSvcException ex)
                    {
                        response = Engine.Error("", ex.Code, ex.Message);
                    }
                }
                await ReplyAsync(pipe, response, stoppingToken).ConfigureAwait(false);
                if (client is null)
                {
                    return;
                }
            }
        }
        catch (Exception ex) when (ex is IOException or OperationCanceledException or ObjectDisposedException)
        {
            // client went away or timed out
        }
    }

    private static Task ReplyAsync(NamedPipeServerStream pipe, Response response, CancellationToken ct) =>
        Protocol.WriteFrameAsync(pipe, Protocol.Serialize(response), ct);

    /// <summary>The caller from its token: user, session and GuildaUsers membership; null with the reason when refused.</summary>
    private (ClientInfo? Client, string Refusal) Identify(NamedPipeServerStream pipe)
    {
        if (!NativeMethods.GetNamedPipeClientSessionId(pipe.SafePipeHandle, out var session))
        {
            return (null, "the caller's session could not be determined");
        }
        var users = GuildaUsersSid();
        ClientInfo? client = null;
        var refusal = "";
        pipe.RunAsClient(() =>
        {
            using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
            if (identity.IsAnonymous || identity.User is null)
            {
                refusal = "anonymous callers are refused";
                return;
            }
            if (users is null)
            {
                refusal = $"the {UsersGroup} group does not exist: run the GuildaOS installer";
                return;
            }
            if (!new WindowsPrincipal(identity).IsInRole(users))
            {
                refusal = $"{identity.Name} is not a member of {UsersGroup}";
                return;
            }
            client = new ClientInfo(identity.User.Value, identity.Name, (int)session);
        });
        if (client is null)
        {
            LogRefused(log, refusal);
        }
        return (client, refusal);
    }

    [LoggerMessage(Level = LogLevel.Warning, Message = "Refused a pipe client: {Reason}")]
    private static partial void LogRefused(ILogger logger, string reason);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Could not identify a pipe client: {Reason}")]
    private static partial void LogIdentifyFailed(ILogger logger, string reason);
}
