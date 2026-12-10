// SPDX-License-Identifier: GPL-3.0-or-later
using System.Globalization;

namespace Guilda.Ui.Client;

/// <summary>A global shortcut as RegisterHotKey takes it: modifier flags and a virtual-key code.</summary>
public sealed record Hotkey(uint Modifiers, uint VirtualKey, string Text)
{
    public const uint Alt = 0x0001;
    public const uint Control = 0x0002;
    public const uint Shift = 0x0004;
    // Auto-repeat does not send the shortcut again while the keys stay down.
    public const uint NoRepeat = 0x4000;
    public const string Default = "Ctrl+Alt+Space";

    private static readonly Dictionary<string, uint> NamedKeys = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Space"] = 0x20, ["Enter"] = 0x0D, ["Tab"] = 0x09, ["Insert"] = 0x2D, ["Home"] = 0x24, ["End"] = 0x23,
        ["PageUp"] = 0x21, ["PageDown"] = 0x22,
    };

    /// <summary>Parse "Ctrl+Alt+Space". Refuses what Windows keeps for itself: the Windows key (its
    /// combinations are reserved for the OS) and F12 (reserved for debuggers), and shortcuts without
    /// Ctrl or Alt, which would swallow ordinary typing.</summary>
    public static Hotkey Parse(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        var parts = text.Split('+', StringSplitOptions.TrimEntries);
        if (parts.Length < 2 || parts.Any(p => p.Length == 0))
        {
            throw new FormatException($"'{text}': use modifiers and one key, like {Default}");
        }
        uint modifiers = 0;
        foreach (var part in parts[..^1])
        {
            var flag = part.ToUpperInvariant() switch
            {
                "CTRL" or "CONTROL" => Control,
                "ALT" => Alt,
                "SHIFT" => Shift,
                "WIN" => throw new FormatException("shortcuts with the Windows key are reserved for Windows"),
                _ => throw new FormatException($"'{part}' is not a modifier (Ctrl, Alt, Shift)"),
            };
            if ((modifiers & flag) != 0)
            {
                throw new FormatException($"'{part}' appears twice");
            }
            modifiers |= flag;
        }
        if ((modifiers & (Control | Alt)) == 0)
        {
            throw new FormatException("a global shortcut needs Ctrl or Alt");
        }
        var key = parts[^1];
        uint vk;
        if (key.Length == 1 && char.IsAsciiLetterOrDigit(key[0]))
        {
            vk = char.ToUpperInvariant(key[0]);
        }
        else if (NamedKeys.TryGetValue(key, out var named))
        {
            vk = named;
        }
        else if (key.Length is 2 or 3 && (key[0] is 'F' or 'f')
                 && int.TryParse(key.AsSpan(1), NumberStyles.None, CultureInfo.InvariantCulture, out var n)
                 && n is >= 1 and <= 24)
        {
            if (n == 12)
            {
                throw new FormatException("F12 is reserved for debuggers");
            }
            vk = (uint)(0x70 + n - 1);
        }
        else
        {
            throw new FormatException($"'{key}' is not a supported key");
        }
        return new Hotkey(modifiers, vk, text);
    }

    public uint RegisterFlags => Modifiers | NoRepeat;
}
