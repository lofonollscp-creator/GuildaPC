// SPDX-License-Identifier: GPL-3.0-or-later
// System Restore through WMI (root\default:SystemRestore).

using System.Management;
using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc;

internal sealed class RestorePoints : IRestorePoints
{
    private const int ModifySettings = 12;      // RESTOREPOINTINFO.dwRestorePtType
    private const int BeginSystemChange = 100;  // RESTOREPOINTINFO.dwEventType

    public RestorePointResult Create(string description)
    {
        try
        {
            var before = LatestSequence();
            using var cls = new ManagementClass(new ManagementScope(@"\\.\root\default"), new ManagementPath("SystemRestore"), null);
            using var args = cls.GetMethodParameters("CreateRestorePoint");
            args["Description"] = description;
            args["RestorePointType"] = ModifySettings;
            args["EventType"] = BeginSystemChange;
            using var result = cls.InvokeMethod("CreateRestorePoint", args, null);
            var code = Convert.ToInt32(result["ReturnValue"], System.Globalization.CultureInfo.InvariantCulture);
            if (code != 0)
            {
                // 1058: the service is disabled; 0x80070422 and similar: System Restore is off for C:.
                return new RestorePointResult(RestorePointOutcome.Unavailable, $"System Restore answered {code}: it may be turned off for C:");
            }
            // Windows silently skips the point when another was made within its frequency limit (24 h by default).
            return LatestSequence() > before
                ? new RestorePointResult(RestorePointOutcome.Created, "created")
                : new RestorePointResult(RestorePointOutcome.AlreadyToday, "Windows already made one in the last 24 hours");
        }
        catch (Exception ex) when (ex is ManagementException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            return new RestorePointResult(RestorePointOutcome.Unavailable, ex.Message);
        }
    }

    private static long LatestSequence()
    {
        using var searcher = new ManagementObjectSearcher(@"root\default", "SELECT SequenceNumber FROM SystemRestore");
        long latest = 0;
        foreach (var point in searcher.Get())
        {
            using (point)
            {
                latest = Math.Max(latest, Convert.ToInt64(point["SequenceNumber"], System.Globalization.CultureInfo.InvariantCulture));
            }
        }
        return latest;
    }
}
