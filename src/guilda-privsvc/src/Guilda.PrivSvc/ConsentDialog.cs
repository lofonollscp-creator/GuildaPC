// SPDX-License-Identifier: GPL-3.0-or-later
// The service's own confirmation: a message box on the caller's desktop, drawn by Windows (not by the
// assistant), defaulting to No, with a time limit. Anything but an explicit Yes is a no.

using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc;

internal sealed class ConsentDialog : IConsent
{
    public const int TimeoutSeconds = 120;

    public bool Ask(ClientInfo client, string title, string text)
    {
        ArgumentNullException.ThrowIfNull(client);
        ArgumentNullException.ThrowIfNull(title);
        ArgumentNullException.ThrowIfNull(text);
        if (client.SessionId <= 0)
        {
            return false; // session 0 has no user to ask
        }
        var style = NativeMethods.MbYesNo | NativeMethods.MbIconWarning | NativeMethods.MbDefButton2
            | NativeMethods.MbSetForeground | NativeMethods.MbTopMost;
        var ok = NativeMethods.WTSSendMessage(IntPtr.Zero, (uint)client.SessionId, title, title.Length * 2, text,
            text.Length * 2, style, TimeoutSeconds, out var response, wait: true);
        return ok && response == NativeMethods.IdYes;
    }
}
