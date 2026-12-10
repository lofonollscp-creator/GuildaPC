// SPDX-License-Identifier: GPL-3.0-or-later
using Microsoft.Win32;

namespace Guilda.Ui.Shell;

/// <summary>Start at sign-in through the user's own Run key (no administrator rights, nothing for other
/// users). On by default; the tray menu turns it off and that choice is remembered.</summary>
internal static class Autostart
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string SettingsKey = @"Software\GuildaOS\Shell";
    private const string ValueName = "GuildaOS";

    private static string Command => $"\"{Environment.ProcessPath}\" --background";

    public static bool Enabled
    {
        get
        {
            using var run = Registry.CurrentUser.OpenSubKey(RunKey);
            return run?.GetValue(ValueName) is string;
        }
    }

    /// <summary>On first start, turn it on unless the user turned it off before. A Run entry that points
    /// somewhere else (an older copy) is corrected.</summary>
    public static void Apply()
    {
        using var settings = Registry.CurrentUser.CreateSubKey(SettingsKey);
        if (settings.GetValue("Autostart") is 0)
        {
            return;
        }
        Set(true);
    }

    public static void Set(bool enabled)
    {
        using (var settings = Registry.CurrentUser.CreateSubKey(SettingsKey))
        {
            settings.SetValue("Autostart", enabled ? 1 : 0, RegistryValueKind.DWord);
        }
        using var run = Registry.CurrentUser.CreateSubKey(RunKey);
        if (enabled)
        {
            run.SetValue(ValueName, Command, RegistryValueKind.String);
        }
        else
        {
            run.DeleteValue(ValueName, throwOnMissingValue: false);
        }
    }
}
