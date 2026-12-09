
$ErrorActionPreference = 'Stop'
if (-not ('LeashConPty' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

public static class LeashConPty {
  const uint EXTENDED_STARTUPINFO_PRESENT = 0x00080000;
  static readonly IntPtr PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE = (IntPtr)0x00020016;
  [StructLayout(LayoutKind.Sequential)] struct COORD { public short X; public short Y; }
  [StructLayout(LayoutKind.Sequential)] struct SECURITY_ATTRIBUTES { public int nLength; public IntPtr lpSecurityDescriptor; [MarshalAs(UnmanagedType.Bool)] public bool bInheritHandle; }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct STARTUPINFO {
    public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
    public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
    public short wShowWindow; public short cbReserved2; public IntPtr lpReserved2;
    public IntPtr hStdInput; public IntPtr hStdOutput; public IntPtr hStdError;
  }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct STARTUPINFOEX { public STARTUPINFO StartupInfo; public IntPtr lpAttributeList; }
  [StructLayout(LayoutKind.Sequential)] struct PROCESS_INFORMATION { public IntPtr hProcess; public IntPtr hThread; public int dwProcessId; public int dwThreadId; }
  [DllImport("kernel32.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)] static extern bool CreatePipe(out IntPtr hReadPipe, out IntPtr hWritePipe, ref SECURITY_ATTRIBUTES lpPipeAttributes, int nSize);
  [DllImport("kernel32.dll", SetLastError = true)] static extern int CreatePseudoConsole(COORD size, IntPtr hInput, IntPtr hOutput, uint dwFlags, out IntPtr phPC);
  [DllImport("kernel32.dll", SetLastError = true)] static extern void ClosePseudoConsole(IntPtr hPC);
  [DllImport("kernel32.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)] static extern bool InitializeProcThreadAttributeList(IntPtr lpAttributeList, int dwAttributeCount, int dwFlags, ref IntPtr lpSize);
  [DllImport("kernel32.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)] static extern bool UpdateProcThreadAttribute(IntPtr lpAttributeList, uint dwFlags, IntPtr Attribute, IntPtr lpValue, IntPtr cbSize, IntPtr lpPreviousValue, IntPtr lpReturnSize);
  [DllImport("kernel32.dll", SetLastError = true)] static extern void DeleteProcThreadAttributeList(IntPtr lpAttributeList);
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] [return: MarshalAs(UnmanagedType.Bool)]
  static extern bool CreateProcessW(string lpApplicationName, StringBuilder lpCommandLine, IntPtr lpProcessAttributes, IntPtr lpThreadAttributes,
    [MarshalAs(UnmanagedType.Bool)] bool bInheritHandles, uint dwCreationFlags, IntPtr lpEnvironment, string lpCurrentDirectory, ref STARTUPINFOEX lpStartupInfo, out PROCESS_INFORMATION lpProcessInformation);
  [DllImport("kernel32.dll", SetLastError = true)] static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);
  [DllImport("kernel32.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)] static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);
  [DllImport("kernel32.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)] static extern bool CloseHandle(IntPtr hObject);

  static string QuoteArg(string arg) {
    if (arg == null) return "\"\"";
    if (arg.Length > 0 && arg.IndexOfAny(new[] { ' ', '\t', '\n', '\v', '"' }) < 0) return arg;
    var sb = new StringBuilder().Append('"'); int bs = 0;
    foreach (char c in arg) {
      if (c == '\\') bs++;
      else if (c == '"') { sb.Append('\\', bs * 2 + 1).Append('"'); bs = 0; }
      else { if (bs > 0) { sb.Append('\\', bs); bs = 0; } sb.Append(c); }
    }
    if (bs > 0) sb.Append('\\', bs * 2);
    return sb.Append('"').ToString();
  }

  static void KillTree(int pid) {
    try {
      var psi = new ProcessStartInfo("taskkill", "/pid " + pid + " /T /F") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
      using (var p = Process.Start(psi)) { if (p != null) p.WaitForExit(3000); }
    } catch {}
  }

  public static int Run(string exePath, string[] args, string cwd, string logPath, int maxWaitMs) {
    IntPtr inRead = IntPtr.Zero, inWrite = IntPtr.Zero, outRead = IntPtr.Zero, outWrite = IntPtr.Zero;
    IntPtr hPC = IntPtr.Zero, attrList = IntPtr.Zero;
    var pi = new PROCESS_INFORMATION();
    Thread reader = null;
    try {
      var sa = new SECURITY_ATTRIBUTES { nLength = Marshal.SizeOf(typeof(SECURITY_ATTRIBUTES)), bInheritHandle = false };
      if (!CreatePipe(out inRead, out inWrite, ref sa, 0) || !CreatePipe(out outRead, out outWrite, ref sa, 0)) return 1;
      if (CreatePseudoConsole(new COORD { X = 120, Y = 40 }, inRead, outWrite, 0, out hPC) != 0) return 1;
      CloseHandle(inRead); inRead = IntPtr.Zero;
      CloseHandle(outWrite); outWrite = IntPtr.Zero;

      var outHandle = new SafeFileHandle(outRead, true); outRead = IntPtr.Zero;
      reader = new Thread(() => {
        try {
          using (var fs = new FileStream(outHandle, FileAccess.Read, 4096, false))
          using (var log = new FileStream(logPath, FileMode.Create, FileAccess.Write, FileShare.ReadWrite)) {
            var buf = new byte[4096]; int n;
            while ((n = fs.Read(buf, 0, buf.Length)) > 0) { log.Write(buf, 0, n); log.Flush(); }
          }
        } catch {}
      }) { IsBackground = true };
      reader.Start();

      IntPtr lpSize = IntPtr.Zero;
      InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref lpSize);
      attrList = Marshal.AllocHGlobal(lpSize);
      if (!InitializeProcThreadAttributeList(attrList, 1, 0, ref lpSize)) return 1;
      if (!UpdateProcThreadAttribute(attrList, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, hPC, (IntPtr)IntPtr.Size, IntPtr.Zero, IntPtr.Zero)) return 1;

      var si = new STARTUPINFOEX(); si.StartupInfo.cb = Marshal.SizeOf(typeof(STARTUPINFOEX)); si.lpAttributeList = attrList;
      var cl = new StringBuilder(QuoteArg(exePath));
      foreach (var a in args) cl.Append(' ').Append(QuoteArg(a));
      if (!CreateProcessW(null, cl, IntPtr.Zero, IntPtr.Zero, false, EXTENDED_STARTUPINFO_PRESENT, IntPtr.Zero, cwd, ref si, out pi)) return 1;

      uint w = WaitForSingleObject(pi.hProcess, (uint)Math.Max(1000, maxWaitMs));
      uint code = 0;
      if (w == 0) GetExitCodeProcess(pi.hProcess, out code);
      else KillTree(pi.dwProcessId);
      return (int)code;
    } finally {
      if (hPC != IntPtr.Zero) ClosePseudoConsole(hPC);
      if (inWrite != IntPtr.Zero) CloseHandle(inWrite);
      if (inRead != IntPtr.Zero) CloseHandle(inRead);
      if (outWrite != IntPtr.Zero) CloseHandle(outWrite);
      if (outRead != IntPtr.Zero) CloseHandle(outRead);
      if (reader != null) reader.Join(1000);
      if (attrList != IntPtr.Zero) { DeleteProcThreadAttributeList(attrList); Marshal.FreeHGlobal(attrList); }
      if (pi.hThread != IntPtr.Zero) CloseHandle(pi.hThread);
      if (pi.hProcess != IntPtr.Zero) CloseHandle(pi.hProcess);
    }
  }
}
'@
}
