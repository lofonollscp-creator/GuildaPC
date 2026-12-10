// SPDX-License-Identifier: GPL-3.0-or-later
// HKLM in the 64-bit view. Only keys under SOFTWARE\Policies reach this class (Rules.ParseRegistryPath).

using System.Runtime.InteropServices;
using Guilda.PrivSvc.Core;
using Microsoft.Win32;
using CoreKind = Guilda.PrivSvc.Core.RegistryValueKind;
using WinKind = Microsoft.Win32.RegistryValueKind;

namespace Guilda.PrivSvc;

internal sealed class RegistryBackend : IRegistryBackend
{
    private static RegistryKey Hklm() => RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);

    public RegValue? ReadValue(string subKey, string valueName)
    {
        using var hklm = Hklm();
        using var key = hklm.OpenSubKey(subKey);
        if (key is null || !key.GetValueNames().Contains(valueName, StringComparer.OrdinalIgnoreCase))
        {
            return null;
        }
        var raw = key.GetValue(valueName, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
        return key.GetValueKind(valueName) switch
        {
            WinKind.String => new RegValue(CoreKind.String, Text: (string)raw!),
            WinKind.ExpandString => new RegValue(CoreKind.ExpandString, Text: (string)raw!),
            WinKind.DWord => new RegValue(CoreKind.Dword, Number: unchecked((uint)(int)raw!)),
            WinKind.QWord => new RegValue(CoreKind.Qword, Number: unchecked((ulong)(long)raw!)),
            WinKind.MultiString => new RegValue(CoreKind.MultiString, Lines: (string[])raw!),
            var other => throw new PrivSvcException(ErrorCode.Denied,
                $"the current value has type {other}, which GuildaOS cannot restore exactly: change it by hand"),
        };
    }

    public bool KeyExists(string subKey)
    {
        using var hklm = Hklm();
        using var key = hklm.OpenSubKey(subKey);
        return key is not null;
    }

    public bool IsLinkOnPath(string subKey)
    {
        // Check every key from SOFTWARE downwards, opening each one itself rather than what it points to.
        var parts = subKey.Split('\\');
        for (var i = 1; i <= parts.Length; i++)
        {
            var path = string.Join('\\', parts[..i]);
            var rc = NativeMethods.RegOpenKeyEx(NativeMethods.HkeyLocalMachine, path, NativeMethods.RegOptionOpenLink,
                NativeMethods.KeyQueryValue | NativeMethods.KeyWow6464Key, out var handle);
            using (handle)
            {
                if (rc != NativeMethods.ErrorSuccess)
                {
                    return false; // missing: nothing below it exists either
                }
                var size = 0;
                rc = NativeMethods.RegQueryValueEx(handle, "SymbolicLinkValue", IntPtr.Zero, out var type, IntPtr.Zero, ref size);
                if (rc == NativeMethods.ErrorSuccess && type == NativeMethods.RegLink)
                {
                    return true;
                }
            }
        }
        return false;
    }

    public void WriteValue(string subKey, string valueName, RegValue value)
    {
        ArgumentNullException.ThrowIfNull(value);
        using var hklm = Hklm();
        using var key = hklm.CreateSubKey(subKey, writable: true);
        switch (value.Kind)
        {
            case CoreKind.String:
                key.SetValue(valueName, value.Text!, WinKind.String);
                break;
            case CoreKind.ExpandString:
                key.SetValue(valueName, value.Text!, WinKind.ExpandString);
                break;
            case CoreKind.Dword:
                key.SetValue(valueName, unchecked((int)(uint)value.Number!.Value), WinKind.DWord);
                break;
            case CoreKind.Qword:
                key.SetValue(valueName, unchecked((long)value.Number!.Value), WinKind.QWord);
                break;
            case CoreKind.MultiString:
                key.SetValue(valueName, value.Lines!.ToArray(), WinKind.MultiString);
                break;
            default:
                throw new PrivSvcException(ErrorCode.InvalidArgument, "value_type is not supported");
        }
    }

    public void DeleteValue(string subKey, string valueName)
    {
        using var hklm = Hklm();
        using var key = hklm.OpenSubKey(subKey, writable: true);
        key?.DeleteValue(valueName, throwOnMissingValue: false);
    }

    public bool DeleteKeyIfEmpty(string subKey)
    {
        using var hklm = Hklm();
        using (var key = hklm.OpenSubKey(subKey))
        {
            if (key is null || key.ValueCount > 0 || key.SubKeyCount > 0)
            {
                return false;
            }
        }
        try
        {
            hklm.DeleteSubKey(subKey, throwOnMissingSubKey: false);
            return true;
        }
        catch (Exception ex) when (ex is InvalidOperationException or UnauthorizedAccessException or ExternalException)
        {
            return false; // something appeared meanwhile, or it is not ours to delete
        }
    }
}
