// SPDX-License-Identifier: GPL-3.0-or-later
using System.Text;

namespace Guilda.Ui.Client;

/// <summary>What the shell was started with: <c>--background</c> (autostart) and <c>--ask &lt;path&gt;...</c>
/// (Explorer's "Ask Guilda", ADR-0015). Everything after <c>--ask</c> is a path.</summary>
public sealed record ShellArgs(bool Background, IReadOnlyList<string> Ask)
{
    public static ShellArgs Parse(IEnumerable<string> args)
    {
        ArgumentNullException.ThrowIfNull(args);
        var background = false;
        var ask = new List<string>();
        var asking = false;
        foreach (var arg in args)
        {
            if (asking)
            {
                ask.Add(arg);
            }
            else if (string.Equals(arg, "--ask", StringComparison.OrdinalIgnoreCase))
            {
                asking = true;
            }
            else if (string.Equals(arg, "--background", StringComparison.OrdinalIgnoreCase))
            {
                background = true;
            }
        }
        return new ShellArgs(background, ask);
    }
}

/// <summary>How a second shell instance hands its <c>--ask</c> paths to the running one (WM_COPYDATA):
/// UTF-16 paths separated by NUL, bounded, absolute paths only.</summary>
public static class AskMessage
{
    /// <summary>The WM_COPYDATA <c>dwData</c> tag ("GASK").</summary>
    public const uint Tag = 0x4741534B;

    /// <summary>Explorer passes every selected item; more than this is cut (the chat takes 10 files anyway,
    /// folders become text).</summary>
    public const int MaxPaths = 64;

    public const int MaxBytes = MaxPaths * 2 * 32_768;

    public static byte[] Encode(IEnumerable<string> paths)
    {
        ArgumentNullException.ThrowIfNull(paths);
        var kept = paths.Where(IsUsable).Take(MaxPaths);
        return Encoding.Unicode.GetBytes(string.Join('\0', kept));
    }

    /// <summary>The paths in a message; empty for anything malformed or too large.</summary>
    public static IReadOnlyList<string> Decode(ReadOnlySpan<byte> data)
    {
        if (data.Length == 0 || data.Length > MaxBytes || data.Length % 2 != 0)
        {
            return [];
        }
        var text = Encoding.Unicode.GetString(data);
        var paths = text.Split('\0');
        return paths.Length > MaxPaths || !paths.All(IsUsable) ? [] : paths;
    }

    private static bool IsUsable(string path) =>
        path.Length is > 0 and <= 32_767 && ChatViewModel.IsAbsolute(path) && !path.Contains('\0', StringComparison.Ordinal);
}

/// <summary>Which chat window the shell opens (core.toml <c>ui.frontend</c>).</summary>
public static class Frontend
{
    public const string WinUI = "winui";
    public const string Tauri = "tauri";

    /// <summary>The Tauri window if configured and installed, else the shell's own WinUI window.</summary>
    public static string Choose(string? configured, bool tauriInstalled) =>
        configured == Tauri && tauriInstalled ? Tauri : WinUI;
}
