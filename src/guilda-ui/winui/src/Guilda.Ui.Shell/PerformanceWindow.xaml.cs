// SPDX-License-Identifier: GPL-3.0-or-later
using Guilda.Ui.Client;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Graphics;

namespace Guilda.Ui.Shell;

/// <summary>The PC panel. All logic is in <see cref="PerformanceViewModel"/> (tested on any OS); this only draws.
/// Closing hides it, like the chat window.</summary>
public sealed partial class PerformanceWindow : Window
{
    private readonly PerformanceViewModel _viewModel;
    private bool _quitting;

    internal PerformanceWindow(IPerformanceRunner runner)
    {
        InitializeComponent();
        _viewModel = new PerformanceViewModel(runner);
        Root.DataContext = _viewModel;
        AppWindow.Closing += (_, e) =>
        {
            if (!_quitting)
            {
                e.Cancel = true;
                AppWindow.Hide();
            }
        };
        var scale = NativeMethods.GetDpiForWindow(WinRT.Interop.WindowNative.GetWindowHandle(this)) / 96.0;
        AppWindow.Resize(new SizeInt32((int)(520 * scale), (int)(680 * scale)));
    }

    public async Task ShowAndRefreshAsync()
    {
        AppWindow.Show();
        Activate();
        await _viewModel.RefreshAsync().ConfigureAwait(true);
    }

    public void Quit()
    {
        _quitting = true;
        Close();
    }

    private async void Refresh_Click(object sender, RoutedEventArgs e) => await _viewModel.RefreshAsync().ConfigureAwait(true);

    private async void GameSession_Click(object sender, RoutedEventArgs e) =>
        await _viewModel.ToggleGameSessionAsync().ConfigureAwait(true);

    private async void Startup_Toggled(object sender, RoutedEventArgs e)
    {
        if (sender is ToggleSwitch { Tag: StartupLine line } toggle && toggle.IsOn != line.Enabled)
        {
            await _viewModel.SetStartupAsync(line, toggle.IsOn).ConfigureAwait(true);
            // The script may have refused (or the user is busy elsewhere): show what is true now.
            toggle.IsOn = line.Enabled;
        }
    }
}
