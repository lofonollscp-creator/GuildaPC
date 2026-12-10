// SPDX-License-Identifier: GPL-3.0-or-later
using System.Runtime.InteropServices;
using Guilda.Ui.Client;
using static Guilda.Ui.Shell.NativeMethods;

namespace Guilda.Ui.Shell;

internal sealed record MenuEntry(int Id, string Text, bool Checked = false, bool Enabled = true)
{
    public static MenuEntry Separator { get; } = new(0, "");
}

/// <summary>A hidden window that owns the tray icon and the global shortcut. It is a plain hidden popup,
/// not a message-only window, because a tray menu needs a window that can come to the foreground.
/// Its messages arrive on the UI thread, which pumps them for WinUI.</summary>
internal sealed unsafe class ShellWindow : IDisposable
{
    public const string ClassName = "GuildaOS.ShellWindow";
    private const int HotkeyId = 1;
    private const uint TrayCallback = WM_APP + 1;
    private static ShellWindow? _instance; // one per process; the window procedure is static
    private readonly uint _taskbarCreated;
    private readonly nint _window;
    private readonly nint _icon;
    private string _tip = "GuildaOS";
    private bool _iconAdded;
    private bool _hotkeyRegistered;

    public ShellWindow(string iconPath)
    {
        if (_instance is not null)
        {
            throw new InvalidOperationException("only one shell window per process");
        }
        _instance = this;
        var module = GetModuleHandle(null);
        var className = Marshal.StringToHGlobalUni(ClassName);
        var wndClass = new WndClassEx
        {
            Size = (uint)sizeof(WndClassEx),
            WndProc = (nint)(delegate* unmanaged<nint, uint, nint, nint, nint>)&WindowProc,
            Instance = module,
            ClassName = className,
        };
        if (RegisterClassEx(wndClass) == 0)
        {
            throw new InvalidOperationException($"RegisterClassEx failed ({Marshal.GetLastPInvokeError()})");
        }
        _window = CreateWindowEx(WS_EX_TOOLWINDOW, ClassName, "GuildaOS", WS_POPUP, 0, 0, 0, 0, 0, 0, module, 0);
        if (_window == 0)
        {
            throw new InvalidOperationException($"CreateWindowEx failed ({Marshal.GetLastPInvokeError()})");
        }
        // Explorer sends this after it restarts; the icon has to be added again then.
        _taskbarCreated = RegisterWindowMessage("TaskbarCreated");
        _icon = LoadImage(0, iconPath, IMAGE_ICON, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON),
                          LR_LOADFROMFILE);
        AddIcon();
    }

    /// <summary>The global shortcut was pressed.</summary>
    public event Action? HotkeyPressed;

    /// <summary>The tray icon was clicked or chosen with the keyboard.</summary>
    public event Action? TrayActivated;

    /// <summary>The tray icon's menu was asked for; return the entries to show.</summary>
    public Func<IReadOnlyList<MenuEntry>>? MenuRequested { get; set; }

    /// <summary>A menu entry was chosen (its id).</summary>
    public event Action<int>? MenuChosen;

    /// <summary>Another shell instance forwarded <c>--ask</c> paths (Explorer's "Ask Guilda").</summary>
    public event Action<IReadOnlyList<string>>? AskReceived;

    /// <summary>Hand <paramref name="paths"/> to the running shell's window, from a second instance.
    /// False if no shell window was found.</summary>
    public static bool ForwardAsk(IReadOnlyList<string> paths)
    {
        var window = FindWindow(ClassName, null);
        if (window == 0)
        {
            return false;
        }
        var data = AskMessage.Encode(paths);
        // This process was started by Explorer with the user's click, so it may lend the foreground to the
        // running shell, which then brings the chat window up.
        AllowSetForegroundWindow(ASFW_ANY);
        fixed (byte* bytes = data)
        {
            var copy = new CopyData { Tag = AskMessage.Tag, Size = (uint)data.Length, Data = (nint)bytes };
            return SendMessage(window, WM_COPYDATA, 0, (nint)(&copy)) != 0;
        }
    }

    public nint Handle => _window;

    /// <summary>Register the shortcut; false if another program already has it.</summary>
    public bool RegisterHotkey(Hotkey hotkey)
    {
        ArgumentNullException.ThrowIfNull(hotkey);
        if (_hotkeyRegistered)
        {
            UnregisterHotKey(_window, HotkeyId);
        }
        _hotkeyRegistered = RegisterHotKey(_window, HotkeyId, hotkey.RegisterFlags, hotkey.VirtualKey);
        return _hotkeyRegistered;
    }

    /// <summary>The tray tooltip: state of the assistant (ready, waiting for approval, disconnected).</summary>
    public void SetTip(string tip)
    {
        _tip = tip.Length > 127 ? tip[..127] : tip;
        var data = IconData(NIF_TIP | NIF_SHOWTIP);
        ShellNotifyIcon(NIM_MODIFY, ref data);
    }

    private NotifyIconData IconData(uint flags)
    {
        var data = new NotifyIconData
        {
            Size = (uint)sizeof(NotifyIconData),
            Window = _window,
            Id = 1,
            Flags = flags,
            CallbackMessage = TrayCallback,
            Icon = _icon,
        };
        var tip = _tip.AsSpan();
        for (var i = 0; i < tip.Length; i++)
        {
            data.Tip[i] = tip[i];
        }
        return data;
    }

    private void AddIcon()
    {
        var data = IconData(NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP);
        _iconAdded = ShellNotifyIcon(NIM_ADD, ref data);
        data.TimeoutOrVersion = NOTIFYICON_VERSION_4;
        ShellNotifyIcon(NIM_SETVERSION, ref data);
    }

    private void ShowMenu(int x, int y)
    {
        var entries = MenuRequested?.Invoke() ?? [];
        var menu = CreatePopupMenu();
        try
        {
            foreach (var entry in entries)
            {
                var flags = entry.Id == 0 ? MF_SEPARATOR
                    : MF_STRING | (entry.Checked ? MF_CHECKED : 0) | (entry.Enabled ? 0 : MF_GRAYED);
                AppendMenu(menu, flags, (nuint)entry.Id, entry.Id == 0 ? null : entry.Text);
            }
            // The menu closes when it loses focus only if its window is in the foreground.
            SetForegroundWindow(_window);
            var chosen = TrackPopupMenuEx(menu, TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY, x, y, _window, 0);
            PostMessage(_window, WM_NULL, 0, 0);
            if (chosen != 0)
            {
                MenuChosen?.Invoke(chosen);
            }
        }
        finally
        {
            DestroyMenu(menu);
        }
    }

    private nint OnMessage(uint message, nint wParam, nint lParam)
    {
        if (message == WM_HOTKEY && wParam == HotkeyId)
        {
            HotkeyPressed?.Invoke();
            return 0;
        }
        if (message == TrayCallback)
        {
            // NOTIFYICON_VERSION_4: the event is the low word of lParam, the anchor point is in wParam.
            var trayEvent = (uint)(lParam & 0xFFFF);
            if (trayEvent is NIN_SELECT or NIN_KEYSELECT or WM_LBUTTONUP)
            {
                TrayActivated?.Invoke();
            }
            else if (trayEvent == WM_CONTEXTMENU)
            {
                ShowMenu((short)(wParam & 0xFFFF), (short)((wParam >> 16) & 0xFFFF));
            }
            return 0;
        }
        if (message == WM_COPYDATA)
        {
            var copy = (CopyData*)lParam;
            if (copy is null || copy->Tag != AskMessage.Tag || copy->Size > AskMessage.MaxBytes)
            {
                return 0;
            }
            var paths = AskMessage.Decode(new ReadOnlySpan<byte>((void*)copy->Data, (int)copy->Size));
            if (paths.Count == 0)
            {
                return 0;
            }
            // The sender waits in SendMessage: act after returning.
            PostAsk(paths);
            return 1;
        }
        if (message == _taskbarCreated && _taskbarCreated != 0)
        {
            AddIcon();
            return 0;
        }
        return DefWindowProc(_window, message, wParam, lParam);
    }

    private void PostAsk(IReadOnlyList<string> paths)
    {
        var handler = AskReceived;
        if (handler is not null)
        {
            Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread()?.TryEnqueue(() => handler(paths));
        }
    }

    [UnmanagedCallersOnly]
    private static nint WindowProc(nint window, uint message, nint wParam, nint lParam)
    {
        try
        {
            var shell = _instance;
            return shell is not null && shell._window == window
                ? shell.OnMessage(message, wParam, lParam)
                : DefWindowProc(window, message, wParam, lParam);
        }
#pragma warning disable CA1031 // an exception must not cross into Windows: it would end the process
        catch (Exception)
#pragma warning restore CA1031
        {
            return 0;
        }
    }

    public void Dispose()
    {
        if (_hotkeyRegistered)
        {
            UnregisterHotKey(_window, HotkeyId);
        }
        if (_iconAdded)
        {
            var data = IconData(0);
            ShellNotifyIcon(NIM_DELETE, ref data);
        }
        if (_icon != 0)
        {
            DestroyIcon(_icon);
        }
        DestroyWindow(_window);
        _instance = null;
    }
}
