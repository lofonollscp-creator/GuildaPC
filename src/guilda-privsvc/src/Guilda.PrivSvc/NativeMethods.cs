// SPDX-License-Identifier: GPL-3.0-or-later
// The Win32 calls .NET has no managed API for.

using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Guilda.PrivSvc;

internal static partial class NativeMethods
{
    public const int ErrorSuccess = 0;
    public const int RegOptionOpenLink = 0x8;
    public const int KeyQueryValue = 0x1;
    public const int KeyWow6464Key = 0x100;
    public const int RegLink = 6;
    public static readonly IntPtr HkeyLocalMachine = unchecked((IntPtr)(int)0x80000002);

    public const int MbYesNo = 0x4;
    public const int MbIconWarning = 0x30;
    public const int MbDefButton2 = 0x100;
    public const int MbSetForeground = 0x10000;
    public const int MbTopMost = 0x40000;
    public const int IdYes = 6;

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool GetNamedPipeClientSessionId(SafePipeHandle pipe, out uint clientSessionId);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool GetNamedPipeClientProcessId(SafePipeHandle pipe, out uint clientProcessId);

    [LibraryImport("advapi32.dll", EntryPoint = "RegOpenKeyExW", StringMarshalling = StringMarshalling.Utf16)]
    public static partial int RegOpenKeyEx(IntPtr key, string subKey, int options, int samDesired, out SafeRegistryHandle result);

    [LibraryImport("advapi32.dll", EntryPoint = "RegQueryValueExW", StringMarshalling = StringMarshalling.Utf16)]
    public static partial int RegQueryValueEx(SafeRegistryHandle key, string valueName, IntPtr reserved, out int type, IntPtr data, ref int dataSize);

    /// <summary>
    /// Shows a message box on the desktop of a session and waits for the answer (or the timeout). The service
    /// runs in session 0; this is the supported way for it to ask the interactive user something.
    /// </summary>
    [LibraryImport("wtsapi32.dll", EntryPoint = "WTSSendMessageW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool WTSSendMessage(IntPtr server, uint sessionId, string title, int titleLength, string message,
        int messageLength, int style, int timeoutSeconds, out int response, [MarshalAs(UnmanagedType.Bool)] bool wait);
}
