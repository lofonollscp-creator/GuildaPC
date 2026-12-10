// SPDX-License-Identifier: GPL-3.0-or-later
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;

namespace Guilda.Ui.Shell;

/// <summary>Toast notifications (unpackaged: Windows takes the name and icon from the shell). They only
/// say that something needs the user; approving always happens in the chat window, never from a toast.</summary>
internal sealed class Toasts : IDisposable
{
    private readonly bool _registered;

    public Toasts(Action onClicked)
    {
        if (!AppNotificationManager.IsSupported())
        {
            return;
        }
        // Subscribe before Register, or a click would start a second process.
        AppNotificationManager.Default.NotificationInvoked += (_, _) => onClicked();
        AppNotificationManager.Default.Register();
        _registered = true;
    }

    public void Show(string title, string text)
    {
        if (!_registered)
        {
            return;
        }
        var notification = new AppNotificationBuilder()
            .AddArgument("action", "open")
            .AddText(title)
            .AddText(text)
            .BuildNotification();
        AppNotificationManager.Default.Show(notification);
    }

    public void Dispose()
    {
        if (_registered)
        {
            AppNotificationManager.Default.Unregister();
        }
    }
}
