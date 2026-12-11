// SPDX-License-Identifier: GPL-3.0-or-later
using System.Diagnostics;
using System.Diagnostics.CodeAnalysis;
using Guilda.Ui.Client;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;

namespace Guilda.Ui.Shell;

/// <summary>The shell host: one per user session. It owns the tray icon, the global shortcut, the toasts,
/// the daemon and the chat window. A second start only brings the first one's window up, or hands its
/// <c>--ask</c> paths (Explorer's "Ask Guilda") to the first one. With <c>ui.frontend = "tauri"</c> the chat is
/// the Tauri window (guilda-chat.exe, next to this exe; ADR-0015), started or brought up from here.</summary>
[SuppressMessage("Design", "CA1001:Types that own disposable fields should be disposable",
    Justification = "The Application object lives as long as the process; QuitAsync releases everything it owns.")]
public partial class App : Application
{
    private const int MenuOpen = 1;
    private const int MenuNewChat = 2;
    private const int MenuUndoUser = 3;
    private const int MenuUndoSystem = 4;
    private const int MenuAutostart = 5;
    private const int MenuQuit = 9;

    private Mutex? _single;
    private EventWaitHandle? _showSignal;
    private RegisteredWaitHandle? _showWait;
    private DispatcherQueue? _ui;
    private MainWindow? _window;
    private ShellWindow? _shell;
    private DaemonHost? _daemon;
    private Toasts? _toasts;
    private InitializeResult? _info;
    private string _hotkeyText = Hotkey.Default;
    private readonly List<string> _pendingAsk = [];
    private bool _tauriMissingShown;

    private static string TauriPath => Path.Join(AppContext.BaseDirectory, "guilda-chat.exe");

    private bool UseTauri
    {
        get
        {
            var configured = _info?.Ui.Frontend;
            var installed = File.Exists(TauriPath);
            if (configured == Frontend.Tauri && !installed && !_tauriMissingShown)
            {
                _tauriMissingShown = true;
                _window?.ShowProblem("ui.frontend is \"tauri\" but guilda-chat.exe is not installed; using this window.");
            }
            return Frontend.Choose(configured, installed) == Frontend.Tauri;
        }
    }

    public App() => InitializeComponent();

    public static new App Current => (App)Application.Current;

    public CoreClient? Client => _daemon?.Client;

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        var shellArgs = ShellArgs.Parse(Environment.GetCommandLineArgs().Skip(1));
        _showSignal = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\GuildaOS.Shell.Show");
        _single = new Mutex(true, @"Local\GuildaOS.Shell", out var first);
        if (!first)
        {
            // The running shell takes the files, or just shows its window.
            if (shellArgs.Ask.Count == 0 || !ShellWindow.ForwardAsk(shellArgs.Ask))
            {
                _showSignal.Set();
            }
            Exit();
            return;
        }
        _ui = DispatcherQueue.GetForCurrentThread();
        _showWait = ThreadPool.RegisterWaitForSingleObject(_showSignal, (_, _) => _ui.TryEnqueue(OpenChat), null, -1, false);

        _window = new MainWindow();
        _toasts = new Toasts(() => _ui.TryEnqueue(OpenChat));
        _shell = new ShellWindow(Path.Join(AppContext.BaseDirectory, "guilda.ico"));
        _shell.HotkeyPressed += ToggleChat;
        _shell.TrayActivated += OpenChat;
        _shell.AskReceived += Ask;
        _shell.MenuRequested = Menu;
        _shell.MenuChosen += OnMenu;
        RegisterHotkey(Hotkey.Default);
        Autostart.Apply();

        _daemon = new DaemonHost();
        _daemon.Connected += (client, info) => _ui.TryEnqueue(async () => await OnConnectedAsync(client, info).ConfigureAwait(true));
        _daemon.Problem += (text, fatal) => _ui.TryEnqueue(() => OnProblem(text, fatal));
        _daemon.Start();

        if (shellArgs.Ask.Count > 0)
        {
            Ask(shellArgs.Ask);
        }
        else if (!shellArgs.Background)
        {
            ShowWindow();
        }
    }

    private void ShowWindow() => _window?.ShowAndFocus();

    /// <summary>The tray, a toast or a second start: the configured chat window.</summary>
    private void OpenChat()
    {
        if (UseTauri)
        {
            LaunchTauri([]);
        }
        else
        {
            ShowWindow();
        }
    }

    private void ToggleChat()
    {
        if (UseTauri)
        {
            LaunchTauri([]); // the Tauri window comes up; it hides itself with its own controls
        }
        else
        {
            _window?.Toggle();
        }
    }

    /// <summary>Files and folders from Explorer's "Ask Guilda": queued until the daemon is connected (the
    /// frontend is known only then), then handed to the chat window.</summary>
    private void Ask(IReadOnlyList<string> paths)
    {
        if (_window?.ViewModel is null)
        {
            _pendingAsk.AddRange(paths);
            ShowWindow();
            return;
        }
        if (UseTauri)
        {
            LaunchTauri(paths);
            return;
        }
        ShowWindow();
        _window.AddPaths(paths);
    }

    /// <summary>Start guilda-chat.exe; its single-instance plugin hands the files to a running window.</summary>
    private void LaunchTauri(IReadOnlyList<string> paths)
    {
        var start = new ProcessStartInfo(TauriPath) { UseShellExecute = false };
        if (paths.Count > 0)
        {
            start.ArgumentList.Add("--ask");
            foreach (var path in paths)
            {
                start.ArgumentList.Add(path);
            }
        }
        try
        {
            using var process = Process.Start(start);
        }
        catch (Exception exc) when (exc is System.ComponentModel.Win32Exception or IOException)
        {
            ShowWindow();
            _window?.ShowProblem($"Could not start guilda-chat.exe: {exc.Message}");
        }
    }

    private async Task OnConnectedAsync(CoreClient client, InitializeResult info)
    {
        _info = info;
        var viewModel = new ChatViewModel(client, action => _ui!.TryEnqueue(() => action()));
        viewModel.ApprovalRequested += prompt =>
        {
            if (_window?.IsShown != true && !UseTauri)
            {
                _toasts?.Show("GuildaOS needs your approval", $"{prompt.Tool}: open the chat to approve or reject it.");
            }
        };
        viewModel.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(ChatViewModel.PendingApprovals) or nameof(ChatViewModel.Connected))
            {
                UpdateTip(viewModel);
            }
        };
        if (info.Ui.Hotkey != _hotkeyText)
        {
            RegisterHotkey(info.Ui.Hotkey);
        }
        UpdateTip(viewModel);
        await _window!.AttachAsync(viewModel, info).ConfigureAwait(true);
        if (_pendingAsk.Count > 0)
        {
            var paths = _pendingAsk.ToList();
            _pendingAsk.Clear();
            if (UseTauri)
            {
                _window.AppWindow.Hide(); // it was shown while connecting; the Tauri window takes over
            }
            Ask(paths);
        }
    }

    private void RegisterHotkey(string text)
    {
        string? problem = null;
        try
        {
            var hotkey = Hotkey.Parse(text);
            if (_shell!.RegisterHotkey(hotkey))
            {
                _hotkeyText = text;
                return;
            }
            problem = $"The shortcut {text} is used by another program: change ui.hotkey in core.toml.";
        }
        catch (FormatException exc)
        {
            problem = $"ui.hotkey: {exc.Message}";
        }
        _window?.ShowProblem(problem);
    }

    private void UpdateTip(ChatViewModel viewModel)
    {
        var state = !viewModel.Connected ? "not connected"
            : viewModel.PendingApprovals > 0 ? $"{viewModel.PendingApprovals} change(s) waiting for approval"
            : "ready";
        _shell?.SetTip($"GuildaOS — {state} ({_hotkeyText})");
    }

    private void OnProblem(string text, bool fatal)
    {
        _shell?.SetTip($"GuildaOS — {(fatal ? "stopped" : "restarting")}");
        _window?.ShowProblem(text);
        if (fatal && _window?.IsShown != true)
        {
            _toasts?.Show("GuildaOS stopped", text);
        }
    }

    // An array, not IReadOnlyList: CsWinRT cannot trim a collection expression of an interface type (CsWinRT1032).
    private MenuEntry[] Menu() =>
    [
        new(MenuOpen, $"Open chat\t{_hotkeyText}"),
        new(MenuNewChat, "New chat", Enabled: Client is not null),
        MenuEntry.Separator,
        new(MenuUndoUser, "Undo the last file change", Enabled: Client is not null),
        new(MenuUndoSystem, "Undo the last system change", Enabled: Client is not null && _info?.Privileged == true),
        MenuEntry.Separator,
        new(MenuAutostart, "Start at sign-in", Checked: Autostart.Enabled),
        MenuEntry.Separator,
        new(MenuQuit, "Quit GuildaOS"),
    ];

    private async void OnMenu(int id)
    {
        switch (id)
        {
            case MenuOpen:
                OpenChat();
                break;
            case MenuNewChat when UseTauri:
                LaunchTauri([]); // the Tauri window has its own "New chat"
                break;
            case MenuNewChat:
                ShowWindow();
                await _window!.NewChatAsync(save: true).ConfigureAwait(true);
                break;
            case MenuUndoUser or MenuUndoSystem:
                // Undo runs on the shell's own connection; with the Tauri window the result is a toast.
                var tauri = UseTauri;
                if (!tauri)
                {
                    ShowWindow();
                }
                if (_window?.ViewModel is { } vm)
                {
                    await vm.UndoAsync(id == MenuUndoUser ? UndoScope.User : UndoScope.System).ConfigureAwait(true);
                    if (tauri && vm.Items.LastOrDefault() is Notice notice)
                    {
                        _toasts?.Show("GuildaOS", notice.Text);
                    }
                }
                break;
            case MenuAutostart:
                Autostart.Set(!Autostart.Enabled);
                break;
            case MenuQuit:
                await QuitAsync().ConfigureAwait(true);
                break;
            default:
                break;
        }
    }

    private async Task QuitAsync()
    {
        if (_daemon is not null)
        {
            await _daemon.DisposeAsync().ConfigureAwait(true);
        }
        _shell?.Dispose();
        _toasts?.Dispose();
        _showWait?.Unregister(null);
        _window?.Quit();
        _single?.ReleaseMutex();
        _single?.Dispose();
        _showSignal?.Dispose();
        Exit();
    }
}
