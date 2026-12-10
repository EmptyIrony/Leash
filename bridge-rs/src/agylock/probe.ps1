
$ErrorActionPreference = 'SilentlyContinue'
if (-not ('WinLockProbe' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class WinLockProbe {
  [StructLayout(LayoutKind.Sequential)] struct RM_UNIQUE_PROCESS { public int dwProcessId; public System.Runtime.InteropServices.ComTypes.FILETIME ProcessStartTime; }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct RM_PROCESS_INFO {
    public RM_UNIQUE_PROCESS Process;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string strAppName;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string strServiceShortName;
    public int ApplicationType; public uint AppStatus; public uint TSSessionId;
    [MarshalAs(UnmanagedType.Bool)] public bool bRestartable;
  }
  [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)] static extern int RmStartSession(out uint pSessionHandle, int dwSessionFlags, StringBuilder strSessionKey);
  [DllImport("rstrtmgr.dll")] static extern int RmEndSession(uint pSessionHandle);
  [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)] static extern int RmRegisterResources(uint pSessionHandle, uint nFiles, string[] rgsFilenames, uint nApplications, IntPtr rgApplications, uint nServices, IntPtr rgServices);
  [DllImport("rstrtmgr.dll")] static extern int RmGetList(uint dwSessionHandle, out uint pnProcInfoNeeded, ref uint pnProcInfo, [In, Out] RM_PROCESS_INFO[] rgAffectedApps, ref uint lpdwRebootReasons);
  public static string GetLockPids(string path) {
    uint handle = 0; var key = new StringBuilder(64);
    if (RmStartSession(out handle, 0, key) != 0) return "";
    try {
      if (RmRegisterResources(handle, 1, new[] { path }, 0, IntPtr.Zero, 0, IntPtr.Zero) != 0) return "";
      uint needed = 0, count = 0, reboot = 0;
      int res = RmGetList(handle, out needed, ref count, null, ref reboot);
      if (res != 234 || needed == 0) return "";
      var infos = new RM_PROCESS_INFO[needed]; count = needed;
      if (RmGetList(handle, out needed, ref count, infos, ref reboot) != 0) return "";
      var pids = new List<string>();
      for (int i = 0; i < count; i++) pids.Add(infos[i].Process.dwProcessId.ToString());
      return string.Join(",", pids);
    } finally { RmEndSession(handle); }
  }
}
'@
}
Get-CimInstance Win32_Process | ForEach-Object { "P $($_.ProcessId) $($_.ParentProcessId)" }
foreach ($t in @({ENTRIES})) {
  $pids = [WinLockProbe]::GetLockPids($t[1])
  if ($pids) { "L $($t[0]) $pids" }
}
