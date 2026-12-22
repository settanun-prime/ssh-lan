# the Start Menu shortcut that gives the taskbar button its icon, and the launcher it starts. Loaded by a background job of app.ps1

# the .exe is built on this PC and is not in the repo, so a new version of the code arrives beside the old .exe: build it again, once
function Update-SshLanLauncher([string]$Root) {
    $exe = Join-Path $Root 'SSH LAN.exe'
    if (-not (Test-Path -LiteralPath $exe)) { return }
    try {
        $want = (Get-Content -LiteralPath (Join-Path $Root 'VERSION') -TotalCount 1).Trim() + '.0'
        if ((Get-Item -LiteralPath $exe).VersionInfo.FileVersion -eq $want) { return }
        [IO.File]::Open($exe, 'Open', 'ReadWrite', 'ReadWrite').Dispose()   # a folder this person may not write to keeps the .exe it has
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        Start-Process -FilePath $ps -WindowStyle Hidden -Wait -ArgumentList '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $Root 'scripts\build-launcher.ps1') + '"')
    } catch { }
}

function Install-SshLanTaskbarShortcut([string]$Root, [string]$AppUserModelId) {
    # Win11 resolves the taskbar icon for our AppUserModelID from a Start Menu .lnk with the same id
    $programs = Join-Path ([Environment]::GetFolderPath('StartMenu')) 'Programs'
    if (-not (Test-Path -LiteralPath $programs)) { return }
    $lnkPath = Join-Path $programs 'SSH LAN Prime Studio.lnk'
    $exe = Join-Path $root 'SSH LAN.exe'
    $ico = Join-Path $root 'assets\ssh-lan.ico'
    if (-not (Test-Path -LiteralPath $exe)) { return }
    # made once: the same shortcut again on every start costs a COM server and a C# compile
    $mark = Join-Path (Initialize-SshLanDataDirectory) 'shortcut.txt'
    $want = "$exe|$((Get-Item -LiteralPath $exe).LastWriteTimeUtc.Ticks)|$AppUserModelId"
    if ((Test-Path -LiteralPath $lnkPath) -and (Test-Path -LiteralPath $mark) -and "$(Get-Content -LiteralPath $mark -TotalCount 1 -Encoding UTF8)" -eq $want) { return }
    try {
        $w = New-Object -ComObject WScript.Shell
        $s = $w.CreateShortcut($lnkPath)
        $s.TargetPath = $exe
        $s.WorkingDirectory = $root
        $s.Description = 'SSH LAN Prime Studio'
        if (Test-Path -LiteralPath $ico) { $s.IconLocation = "$ico,0" }
        $s.Save()
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($s)
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($w)
    } catch { return }
    # stamp System.AppUserModel.ID on the shortcut (WScript cannot)
    try {
        if (-not ("SshLanLnkAumid" -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
public static class SshLanLnkAumid {
  [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class ShellLink { }
  [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
  interface IShellLinkW {
    void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszFile, int cch, IntPtr pfd, int fFlags);
    void GetIDList(out IntPtr ppidl); void SetIDList(IntPtr pidl);
    void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszName, int cch);
    void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
    void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszDir, int cch);
    void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
    void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszArgs, int cch);
    void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
    void GetHotkey(out short pwHotkey); void SetHotkey(short wHotkey);
    void GetShowCmd(out int piShowCmd); void SetShowCmd(int iShowCmd);
    void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder pszIconPath, int cch, out int piIcon);
    void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
    void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, int dwReserved);
    void Resolve(IntPtr hwnd, int fFlags); void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
  }
  [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
  interface IPropertyStore {
    void GetCount(out uint cProps); void GetAt(uint iProp, out PropertyKey pkey);
    void GetValue(ref PropertyKey key, out PropVariant pv); void SetValue(ref PropertyKey key, ref PropVariant pv); void Commit();
  }
  [StructLayout(LayoutKind.Sequential, Pack=4)] struct PropertyKey { public Guid fmtid; public uint pid; }
  [StructLayout(LayoutKind.Explicit)] struct PropVariant {
    [FieldOffset(0)] public ushort vt;
    [FieldOffset(8)] public IntPtr p;
  }
  public static void SetAppUserModelId(string lnkPath, string aumid) {
    var link = (IShellLinkW)new ShellLink();
    var file = (IPersistFile)link;
    file.Load(lnkPath, 2); // STGM_READWRITE
    var store = (IPropertyStore)link;
    var key = new PropertyKey { fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), pid = 5 };
    var pv = new PropVariant { vt = 31, p = Marshal.StringToCoTaskMemUni(aumid) };
    try { store.SetValue(ref key, ref pv); store.Commit(); file.Save(null, true); }
    finally { Marshal.FreeCoTaskMem(pv.p); }
  }
}
'@
        }
        [SshLanLnkAumid]::SetAppUserModelId($lnkPath, $AppUserModelId)
        Set-Content -LiteralPath $mark -Value $want -Encoding UTF8
    } catch { }
}
