// SPDX-License-Identifier: GPL-3.0-or-later
using System.Diagnostics.CodeAnalysis;
using Guilda.Ui.Client;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;

namespace Guilda.Ui.Shell;

/// <summary>The shell host: one per user session. It owns the tray icon, the global shortcut, the toasts,
/// the daemon and the chat window. A second start only brings the first one's window up.</summary>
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

    public App() => InitializeComponent();

    public static new App Current => (App)Application.Current;

    public CoreClient? Client => _daemon?.Client;

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _showSignal = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\GuildaOS.Shell.Show");
        _single = new Mutex(true, @"Local\GuildaOS.Shell", out var first);
        if (!first)
        {
            _showSignal.Set(); // the running shell shows its window
            Exit();
            return;
        }
        _ui = DispatcherQueue.GetForCurrentThread();
        _showWait = ThreadPool.RegisterWaitForSingleObject(_showSignal, (_, _) => _ui.TryEnqueue(ShowWindow), null, -1, false);

        _window = new MainWindow();
        _toasts = new Toasts(() => _ui.TryEnqueue(ShowWindow));
        _shell = new ShellWindow(Path.Join(AppContext.BaseDirectory, "guilda.ico"));
        _shell.HotkeyPressed += () => _window.Toggle();
        _shell.TrayActivated += ShowWindow;
        _shell.MenuRequested = Menu;
        _shell.MenuChosen += OnMenu;
        RegisterHotkey(Hotkey.Default);
        Autostart.Apply();

        _daemon = new DaemonHost();
        _daemon.Connected += (client, info) => _ui.TryEnqueue(async () => await OnConnectedAsync(client, info).ConfigureAwait(true));
        _daemon.Problem += (text, fatal) => _ui.TryEnqueue(() => OnProblem(text, fatal));
        _daemon.Start();

        if (!Environment.GetCommandLineArgs().Contains("--background", StringComparer.OrdinalIgnoreCase))
        {
            ShowWindow();
        }
    }

    private void ShowWindow() => _window?.ShowAndFocus();

    private async Task OnConnectedAsync(CoreClient client, InitializeResult info)
    {
        _info = info;
        var viewModel = new ChatViewModel(client, action => _ui!.TryEnqueue(() => action()));
        viewModel.ApprovalRequested += prompt =>
        {
            if (_window?.IsShown != true)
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

    private IReadOnlyList<MenuEntry> Menu() =>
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
                ShowWindow();
                break;
            case MenuNewChat:
                ShowWindow();
                await _window!.NewChatAsync(save: true).ConfigureAwait(true);
                break;
            case MenuUndoUser or MenuUndoSystem:
                ShowWindow();
                if (_window?.ViewModel is { } vm)
                {
                    await vm.UndoAsync(id == MenuUndoUser ? UndoScope.User : UndoScope.System).ConfigureAwait(true);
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
