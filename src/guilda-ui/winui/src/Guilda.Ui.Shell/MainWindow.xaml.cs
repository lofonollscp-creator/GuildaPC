// SPDX-License-Identifier: GPL-3.0-or-later
using System.Collections.Specialized;
using System.Globalization;
using Guilda.Ui.Client;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Graphics;
using Windows.System;

namespace Guilda.Ui.Shell;

/// <summary>The floating chat window. Closing hides it; the shortcut and the tray icon bring it back.</summary>
public sealed partial class MainWindow : Window
{
    private bool _quitting;
    private string? _provider;
    private bool _filling;
    private readonly PerformanceRunner? _performance = PerformanceRunner.FindInstalled();
    private PerformanceWindow? _performanceWindow;

    public MainWindow()
    {
        InitializeComponent();
        AppWindow.Closing += (_, e) =>
        {
            if (!_quitting)
            {
                e.Cancel = true;
                AppWindow.Hide();
            }
        };
        var scale = NativeMethods.GetDpiForWindow(WinRT.Interop.WindowNative.GetWindowHandle(this)) / 96.0;
        AppWindow.Resize(new SizeInt32((int)(560 * scale), (int)(760 * scale)));
        var escape = new KeyboardAccelerator { Key = VirtualKey.Escape };
        escape.Invoked += (_, e) =>
        {
            AppWindow.Hide();
            e.Handled = true;
        };
        Root.KeyboardAccelerators.Add(escape);
        // Without the installed performance tools (ADR-0022) there is nothing for the PC panel to show.
        PcButton.Visibility = _performance is null ? Visibility.Collapsed : Visibility.Visible;
    }

    public ChatViewModel? ViewModel { get; private set; }

    public bool IsShown => AppWindow.IsVisible;

    public void ShowAndFocus()
    {
        AppWindow.Show();
        Activate();
        NativeMethods.SetForegroundWindow(WinRT.Interop.WindowNative.GetWindowHandle(this));
        Input.Focus(FocusState.Programmatic);
    }

    public void Toggle()
    {
        if (IsShown)
        {
            AppWindow.Hide();
        }
        else
        {
            ShowAndFocus();
        }
    }

    public void Quit()
    {
        _quitting = true;
        _performanceWindow?.Quit();
        Close();
    }

    /// <summary>Use a new connection's session (first start, or after the daemon was restarted).</summary>
    public async Task AttachAsync(ChatViewModel viewModel, InitializeResult info)
    {
        ArgumentNullException.ThrowIfNull(viewModel);
        ArgumentNullException.ThrowIfNull(info);
        if (ViewModel is not null)
        {
            ViewModel.Items.CollectionChanged -= OnItemsChanged;
            ViewModel.PropertyChanged -= OnViewModelChanged;
            ViewModel.PendingAttachments.CollectionChanged -= OnPendingChanged;
        }
        ViewModel = viewModel;
        viewModel.Items.CollectionChanged += OnItemsChanged;
        viewModel.PropertyChanged += OnViewModelChanged;
        viewModel.PendingAttachments.CollectionChanged += OnPendingChanged;
        viewModel.SupportsAttachments = info.Supports("attachments");
        AttachButton.IsEnabled = viewModel.SupportsAttachments;
        OnPendingChanged(null, null);
        _filling = true;
        ProviderBox.Items.Clear();
        foreach (var provider in info.Providers.Where(p => p.Model is not null))
        {
            ProviderBox.Items.Add(provider.Name);
        }
        _provider ??= info.Providers.FirstOrDefault(p => p.Default)?.Name;
        ProviderBox.SelectedItem = _provider;
        _filling = false;
        UndoSystemItem.IsEnabled = info.Privileged;
        Root.DataContext = viewModel;
        UpdateSendButton();
        await viewModel.OpenAsync(new SessionOpenParams(Provider: _provider)).ConfigureAwait(true);
    }

    public void ShowProblem(string text)
    {
        StatusText.Text = text;
        ViewModel?.Items.Add(new Notice(text, true));
    }

    private void OnItemsChanged(object? sender, NotifyCollectionChangedEventArgs e)
    {
        if (ViewModel is { Items.Count: > 0 } vm)
        {
            ItemsList.ScrollIntoView(vm.Items[^1]);
        }
    }

    private void OnPendingChanged(object? sender, NotifyCollectionChangedEventArgs? e)
    {
        var files = ViewModel?.PendingAttachments ?? [];
        PendingPanel.Visibility = files.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        PendingText.Text = "To send: " + string.Join(", ", files.Select(ChatViewModel.FileName));
    }

    /// <summary>Files go to the next message; a folder is named in the text instead (the assistant can look
    /// inside it with its own tools).</summary>
    public void AddPaths(IEnumerable<string> paths)
    {
        ArgumentNullException.ThrowIfNull(paths);
        var files = new List<string>();
        foreach (var path in paths)
        {
            if (Directory.Exists(path))
            {
                Input.Text = (Input.Text.TrimEnd() + Environment.NewLine + "Folder: " + path).TrimStart();
            }
            else
            {
                files.Add(path);
            }
        }
        if (files.Count > 0)
        {
            ViewModel?.AddAttachments(files);
        }
    }

    private async void Attach_Click(object sender, RoutedEventArgs e)
    {
        var picker = new Windows.Storage.Pickers.FileOpenPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        picker.FileTypeFilter.Add("*");
        var picked = await picker.PickMultipleFilesAsync();
        if (picked is { Count: > 0 })
        {
            AddPaths(picked.Select(f => f.Path));
        }
    }

    private void RemoveFiles_Click(object sender, RoutedEventArgs e) => ViewModel?.PendingAttachments.Clear();

    private void Root_DragOver(object sender, DragEventArgs e)
    {
        if (ViewModel?.SupportsAttachments == true
            && e.DataView.Contains(Windows.ApplicationModel.DataTransfer.StandardDataFormats.StorageItems))
        {
            e.AcceptedOperation = Windows.ApplicationModel.DataTransfer.DataPackageOperation.Copy;
        }
    }

    private async void Root_Drop(object sender, DragEventArgs e)
    {
        if (e.DataView.Contains(Windows.ApplicationModel.DataTransfer.StandardDataFormats.StorageItems))
        {
            var items = await e.DataView.GetStorageItemsAsync();
            AddPaths(items.Select(i => i.Path).Where(p => !string.IsNullOrEmpty(p)));
        }
    }

    private void OnViewModelChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(ChatViewModel.IsBusy) or nameof(ChatViewModel.Connected))
        {
            UpdateSendButton();
        }
    }

    private void UpdateSendButton()
    {
        SendButton.Content = ViewModel?.IsBusy == true ? "Stop" : "Send";
        SendButton.IsEnabled = ViewModel?.Connected == true;
    }

    private async Task SendAsync()
    {
        if (ViewModel is null)
        {
            return;
        }
        if (ViewModel.IsBusy)
        {
            await ViewModel.CancelAsync().ConfigureAwait(true);
            return;
        }
        var text = Input.Text.Trim();
        if (await ViewModel.SendAsync(text).ConfigureAwait(true))
        {
            Input.Text = "";
        }
    }

    private async void Send_Click(object sender, RoutedEventArgs e) => await SendAsync().ConfigureAwait(true);

    private async void Input_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key != VirtualKey.Enter)
        {
            return;
        }
        var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift);
        if (shift.HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down))
        {
            return; // a new line
        }
        e.Handled = true;
        await SendAsync().ConfigureAwait(true);
    }

    private async void Approve_Click(object sender, RoutedEventArgs e) => await AnswerAsync(sender, true).ConfigureAwait(true);

    private async void Reject_Click(object sender, RoutedEventArgs e) => await AnswerAsync(sender, false).ConfigureAwait(true);

    private async Task AnswerAsync(object sender, bool approved)
    {
        if (ViewModel is not null && sender is FrameworkElement { Tag: ApprovalPrompt prompt })
        {
            await ViewModel.RespondAsync(prompt, approved).ConfigureAwait(true);
        }
    }

    private async void NewChat_Click(object sender, RoutedEventArgs e) => await NewChatAsync(save: true).ConfigureAwait(true);

    private async void NewPrivateChat_Click(object sender, RoutedEventArgs e) => await NewChatAsync(save: false).ConfigureAwait(true);

    public async Task NewChatAsync(bool save)
    {
        if (ViewModel is not null)
        {
            await ViewModel.OpenAsync(new SessionOpenParams(Provider: _provider, Save: save)).ConfigureAwait(true);
        }
    }

    private async void Provider_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_filling || ProviderBox.SelectedItem is not string name || name == _provider)
        {
            return;
        }
        _provider = name;
        await NewChatAsync(save: true).ConfigureAwait(true);
    }

    private async void HistoryMenu_Opening(object sender, object e)
    {
        HistoryMenu.Items.Clear();
        if (ViewModel is not { } vm)
        {
            return;
        }
        HistoryListResult list;
        try
        {
            list = await ViewModelClient().ListHistoryAsync().ConfigureAwait(true);
        }
        catch (Exception exc) when (exc is RpcException or IOException)
        {
            HistoryMenu.Items.Add(new MenuFlyoutItem { Text = exc.Message, IsEnabled = false });
            return;
        }
        if (list.Conversations.Count == 0)
        {
            HistoryMenu.Items.Add(new MenuFlyoutItem { Text = "No saved conversations", IsEnabled = false });
            return;
        }
        foreach (var conversation in list.Conversations.Take(20))
        {
            var when = DateTimeOffset.TryParse(conversation.Updated, CultureInfo.InvariantCulture, DateTimeStyles.None, out var t)
                ? t.ToLocalTime().ToString("g", CultureInfo.CurrentCulture) : "";
            var item = new MenuFlyoutItem
            {
                Text = $"{(conversation.Title.Length > 0 ? conversation.Title : "(untitled)")}  ·  {when}",
                IsEnabled = conversation.Readable,
            };
            var id = conversation.Id;
            item.Click += async (_, _) =>
                await vm.OpenAsync(new SessionOpenParams(ConversationId: id)).ConfigureAwait(true);
            HistoryMenu.Items.Add(item);
        }
        HistoryMenu.Items.Add(new MenuFlyoutSeparator());
        if (vm.ConversationId is { } current)
        {
            var deleteThis = new MenuFlyoutItem { Text = "Delete this conversation" };
            deleteThis.Click += async (_, _) => await DeleteAsync(current).ConfigureAwait(true);
            HistoryMenu.Items.Add(deleteThis);
        }
        var deleteAll = new MenuFlyoutItem { Text = "Delete all history…" };
        deleteAll.Click += async (_, _) => await DeleteAsync(null).ConfigureAwait(true);
        HistoryMenu.Items.Add(deleteAll);
    }

    private static CoreClient ViewModelClient() => App.Current.Client ?? throw new IOException("guilda-core is not connected");

    private async Task DeleteAsync(string? conversationId)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            Title = conversationId is null ? "Delete all saved conversations?" : "Delete this conversation?",
            Content = "This cannot be undone.",
            PrimaryButtonText = "Delete",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary)
        {
            return;
        }
        try
        {
            var client = ViewModelClient();
            var result = conversationId is null
                ? await client.DeleteAllHistoryAsync().ConfigureAwait(true)
                : await client.DeleteConversationAsync(conversationId).ConfigureAwait(true);
            ViewModel?.Items.Add(new Notice($"Deleted {result.Deleted} conversation(s).", false));
            if (conversationId is not null || ViewModel?.ConversationId is not null)
            {
                await NewChatAsync(save: true).ConfigureAwait(true);
            }
        }
        catch (Exception exc) when (exc is RpcException or IOException)
        {
            ViewModel?.Items.Add(new Notice(exc.Message, true));
        }
    }

    private async void UndoUser_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null)
        {
            await ViewModel.UndoAsync(UndoScope.User).ConfigureAwait(true);
        }
    }

    private async void UndoSystem_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null)
        {
            ViewModel.Items.Add(new Notice("Confirm the undo in the GuildaPrivSvc dialog…", false));
            await ViewModel.UndoAsync(UndoScope.System).ConfigureAwait(true);
        }
    }

    private void Hide_Click(object sender, RoutedEventArgs e) => AppWindow.Hide();

    private async void Pc_Click(object sender, RoutedEventArgs e)
    {
        if (_performance is null)
        {
            return;
        }
        _performanceWindow ??= new PerformanceWindow(_performance);
        await _performanceWindow.ShowAndRefreshAsync().ConfigureAwait(true);
    }
}
