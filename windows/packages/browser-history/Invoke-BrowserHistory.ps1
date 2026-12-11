[CmdletBinding()]
param(
    [string]$Action = '',
    [string]$Root = '',
    [string]$UsersRoot = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:BhSelf = $MyInvocation.MyCommand.Path
if (-not $Root) { $Root = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'Relian\BrowserHistory' }
if (-not $UsersRoot) {
    $UsersRoot = "$env:SystemDrive\Users"
    try {
        $pd = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -Name ProfilesDirectory -ErrorAction Stop).ProfilesDirectory
        if ($pd) { $UsersRoot = [Environment]::ExpandEnvironmentVariables($pd) }
    } catch { }
}
$script:BhTaskPath = '\Relian\'
$script:BhTaskName = 'Browser History'
$script:BhMaxLogBytes = 10MB
$script:BhMaxRowsPerProfile = 5000
$script:BhMaxTitle = 256
$script:BhMaxUrl = 1024
$script:BhMaxName = 128
$script:BhLockWaitMs = 60000
$script:BhMaxCopyBytes = 512MB
$script:BhSqlMaxLength = 16MB
$script:BhRunSeconds = 150
$script:BhTaskSeconds = 210
$script:BhTaskLimitSeconds = 240
$script:BhTaskLeft = [double]::PositiveInfinity
$script:BhTaskRun = $false
$script:BhProcessStart = { [Diagnostics.Process]::GetCurrentProcess().StartTime }
$script:BhRunClock = $null
$script:BhNewClock = { [Diagnostics.Stopwatch]::StartNew() }
$script:BhSetAside = [Collections.Generic.List[string]]::new()
$script:BhDiscoverySeconds = 75
$script:BhMaxTimeouts = 3
$script:BhCopyLeft = $script:BhMaxCopyBytes
$script:BhFullReadMinutes = 60
$script:BhRunBytes = 4MB
$script:BhDirSddl = 'O:SYG:SYD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'
$script:BhTrusted = @('SY', 'BA', 'S-1-5-18', 'S-1-5-32-544')
$script:BhReplaceMask = 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x40 -bor 0x10000000
$script:BhWriteMask = $script:BhReplaceMask -bor 0x2 -bor 0x4 -bor 0x10 -bor 0x100 -bor 0x40000000
$script:BhPrivateMask = $script:BhWriteMask -bor 0x1 -bor 0x80000000
$script:BhRightCodes = @{
    GA = 0x10000000; GW = 0x40000000; GR = 0x80000000; GX = 0x20000000; FA = 0x1F01FF; FW = 0x120116; FR = 0x120089
    FX = 0x1200A0; SD = 0x10000; RC = 0x20000; WD = 0x40000; WO = 0x80000; CC = 0x1; DC = 0x2; LC = 0x4; SW = 0x8
    RP = 0x10; WP = 0x20; DT = 0x40; LO = 0x80; CR = 0x100
}
$script:BhChromiumTypes = @('link', 'typed', 'auto_bookmark', 'auto_subframe', 'manual_subframe', 'generated',
    'auto_toplevel', 'form_submit', 'reload', 'keyword', 'keyword_generated')
$script:BhFirefoxTypes = @{ 1 = 'link'; 2 = 'typed'; 3 = 'bookmark'; 4 = 'embed'; 5 = 'redirect_permanent'
    6 = 'redirect_temporary'; 7 = 'download'; 8 = 'framed_link'; 9 = 'reload' }
$script:BhChromium = [ordered]@{
    chrome = 'AppData\Local\Google\Chrome\User Data'
    edge   = 'AppData\Local\Microsoft\Edge\User Data'
    brave  = 'AppData\Local\BraveSoftware\Brave-Browser\User Data'
    opera  = 'AppData\Roaming\Opera Software\Opera Stable'
}
$script:BhFirefox = 'AppData\Roaming\Mozilla\Firefox\Profiles'
$script:BhNow = $null
$script:BhInterop = ''
$script:BhReadSddl = { param($Path) (Get-Acl -LiteralPath $Path).Sddl }
$script:BhNewLockedDir = {
    param($Path, $Sddl)
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetSecurityDescriptorSddlForm($Sddl)
    [void][IO.Directory]::CreateDirectory($Path, $acl)
}
$script:BhRegisterTask = {
    param($ScriptPath, $Arguments)
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $action = New-ScheduledTaskAction -Execute $ps -Argument $Arguments
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 15)
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 6
    $principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskPath $script:BhTaskPath -TaskName $script:BhTaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force -ErrorAction Stop | Out-Null
}
if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
    $script:BhHandlePath = { param($Stream) [RelianBhWin]::FinalPath($Stream.SafeFileHandle.DangerousGetHandle()) }
    $script:BhDirPath = { param($Path) [RelianBhWin]::DirFinalPath($Path) }
} else {
    $script:BhHandlePath = { param($Stream) (Get-Item -LiteralPath "/proc/self/fd/$($Stream.SafeFileHandle.DangerousGetHandle().ToInt32())").LinkTarget }
    $script:BhDirPath = { param($Path) $r = [string](& realpath -- $Path); if ($LASTEXITCODE -ne 0) { throw "realpath failed for $Path ($LASTEXITCODE)" }; $r }
}
$script:BhSignedIn = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { { [RelianBhWin]::SignedInSessions() -gt 0 } } else { { $true } }
$script:BhRegKeys = { param($Path) @(Get-ChildItem -LiteralPath $Path -ErrorAction Stop | ForEach-Object PSChildName) }
$script:BhRegValue = { param($Path, $Name) $k = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue; if ($k) { $k.GetValue($Name) } }
$script:BhUnregisterTask = {
    if (Get-ScheduledTask -TaskPath $script:BhTaskPath -TaskName $script:BhTaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskPath $script:BhTaskPath -TaskName $script:BhTaskName -Confirm:$false -ErrorAction Stop
    }
}
function Initialize-BhSqlite([string]$Library = 'winsqlite3.dll', [string]$Cache = '') {
    if ('RelianBhSqlite' -as [type]) { return }
    $source = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
// The run's time budget ran out: a signal of its own, so nothing is classified by message text.
public class RelianBhBudgetException : Exception { public RelianBhBudgetException(string message) : base(message) {} }
public static class RelianBhSqlite {
    const string L = "__LIB__";
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_open_v2(byte[] name, out IntPtr db, int flags, IntPtr vfs);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_close_v2(IntPtr db);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern IntPtr sqlite3_errmsg(IntPtr db);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int n, out IntPtr stmt, IntPtr tail);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_step(IntPtr stmt);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_finalize(IntPtr stmt);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_bind_int64(IntPtr stmt, int i, long v);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_bind_text(IntPtr stmt, int i, byte[] v, int n, IntPtr destructor);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_column_count(IntPtr stmt);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_column_type(IntPtr stmt, int i);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern long sqlite3_column_int64(IntPtr stmt, int i);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern IntPtr sqlite3_column_text(IntPtr stmt, int i);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_column_bytes(IntPtr stmt, int i);
    public static int MaxTextBytes = 8192;
    static byte[] Z(string s) { return Encoding.UTF8.GetBytes(s + "\0"); }
    static string Utf8(IntPtr p, int n) {
        if (p == IntPtr.Zero) { return null; }
        byte[] b = new byte[n];
        Marshal.Copy(p, b, 0, n);
        return Encoding.UTF8.GetString(b);
    }
    static string Err(IntPtr db) {
        IntPtr p = sqlite3_errmsg(db);
        if (p == IntPtr.Zero) { return "unknown error"; }
        int n = 0;
        while (Marshal.ReadByte(p, n) != 0) { n++; }
        return Utf8(p, n);
    }
    public static IntPtr Open(string path, bool readOnly) {
        IntPtr db;
        int rc = sqlite3_open_v2(Z(path), out db, readOnly ? 1 : 6, IntPtr.Zero);
        if (rc != 0) {
            string m = db == IntPtr.Zero ? ("open failed " + rc) : Err(db);
            sqlite3_close_v2(db);
            throw new Exception("sqlite open: " + m);
        }
        return db;
    }
    public static void Close(IntPtr db) { sqlite3_close_v2(db); }
    [UnmanagedFunctionPointer(CallingConvention.Winapi)] public delegate int ProgressCallback(IntPtr arg);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern void sqlite3_progress_handler(IntPtr db, int n, ProgressCallback cb, IntPtr arg);
    [DllImport(L, CallingConvention = CallingConvention.Winapi)] static extern int sqlite3_limit(IntPtr db, int id, int value);
    static long deadline;
    static readonly ProgressCallback progress = new ProgressCallback(OnProgress);  // kept alive for SQLite's pointer
    static int OnProgress(IntPtr arg) { return DateTime.UtcNow.Ticks > deadline ? 1 : 0; }
    // Every query on db stops ("interrupted") once deadlineUtc passes; no string or blob may exceed maxLength bytes.
    public static void Guard(IntPtr db, DateTime deadlineUtc, int maxLength) {
        deadline = deadlineUtc.Ticks;
        sqlite3_limit(db, 0, maxLength);  // SQLITE_LIMIT_LENGTH
        sqlite3_progress_handler(db, 1000, progress, IntPtr.Zero);
    }
    // One statement; ?1..?n bound from args (long or string). Rows as object[]: long, string or null.
    public static List<object[]> Query(IntPtr db, string sql, object[] args) {
        IntPtr st;
        if (sqlite3_prepare_v2(db, Z(sql), -1, out st, IntPtr.Zero) != 0) { throw new Exception("sqlite prepare: " + Err(db)); }
        try {
            for (int i = 0; i < args.Length; i++) {
                if (args[i] is string) { byte[] t = Encoding.UTF8.GetBytes((string)args[i]); sqlite3_bind_text(st, i + 1, t, t.Length, new IntPtr(-1)); }
                else { sqlite3_bind_int64(st, i + 1, Convert.ToInt64(args[i])); }
            }
            List<object[]> rows = new List<object[]>();
            while (true) {
                int rc = sqlite3_step(st);
                if (rc == 101) { return rows; }
                if (rc == 9) { throw new RelianBhBudgetException("sqlite step: interrupted at the run's deadline"); }  // SQLITE_INTERRUPT, from the progress handler
                if (rc != 100) { throw new Exception("sqlite step: " + Err(db)); }
                int c = sqlite3_column_count(st);
                object[] row = new object[c];
                for (int i = 0; i < c; i++) {
                    int t = sqlite3_column_type(st, i);
                    if (t == 1) { row[i] = sqlite3_column_int64(st, i); }
                    else if (t == 5) { row[i] = null; }
                    else { IntPtr p = sqlite3_column_text(st, i); row[i] = Utf8(p, Math.Min(sqlite3_column_bytes(st, i), MaxTextBytes)); }
                }
                rows.Add(row);
            }
        } finally { sqlite3_finalize(st); }
    }
}
'@
    $win = @'
public static class RelianBhWin {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern uint GetFinalPathNameByHandleW(IntPtr h, StringBuilder buf, uint n, uint flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
    // Where an open handle really is: every junction, symlink and mount on the way resolved.
    public static string FinalPath(IntPtr h) {
        StringBuilder sb = new StringBuilder(2048);
        uint n = GetFinalPathNameByHandleW(h, sb, 2048, 0);
        if (n == 0 || n >= 2048) { throw new Exception("GetFinalPathNameByHandle failed " + Marshal.GetLastWin32Error()); }
        string p = sb.ToString();
        if (p.StartsWith(@"\\?\UNC\")) { return @"\\" + p.Substring(8); }
        return p.StartsWith(@"\\?\") ? p.Substring(4) : p;
    }
    [DllImport("wtsapi32.dll", SetLastError = true)] static extern bool WTSEnumerateSessionsW(IntPtr server, int reserved, int version, out IntPtr info, out int count);
    [DllImport("wtsapi32.dll", SetLastError = true)] static extern bool WTSQuerySessionInformationW(IntPtr server, int session, int infoClass, out IntPtr buffer, out int bytes);
    [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr p);
    [StructLayout(LayoutKind.Sequential)] struct WtsSession { public int SessionId; public IntPtr StationName; public int State; }
    // Sessions a user is signed in to: WTSActive (0) or WTSDisconnected (4) with a user name (WTSUserName, 5). The logon
    // screen and session 0 have none. A session whose user cannot be read counts as signed in.
    public static int SignedInSessions() {
        IntPtr info; int count;
        if (!WTSEnumerateSessionsW(IntPtr.Zero, 0, 1, out info, out count)) { throw new Exception("WTSEnumerateSessions failed " + Marshal.GetLastWin32Error()); }
        int n = 0;
        try {
            int size = Marshal.SizeOf(typeof(WtsSession));
            for (int i = 0; i < count; i++) {
                WtsSession s = (WtsSession)Marshal.PtrToStructure(new IntPtr(info.ToInt64() + (long)i * size), typeof(WtsSession));
                if (s.State != 0 && s.State != 4) { continue; }
                IntPtr name; int bytes;
                if (!WTSQuerySessionInformationW(IntPtr.Zero, s.SessionId, 5, out name, out bytes)) { n++; continue; }
                try { if (!String.IsNullOrEmpty(Marshal.PtrToStringUni(name))) { n++; } } finally { WTSFreeMemory(name); }
            }
        } finally { WTSFreeMemory(info); }
        return n;
    }
    // The same for a folder (FILE_READ_ATTRIBUTES, FILE_FLAG_BACKUP_SEMANTICS).
    public static string DirFinalPath(string path) {
        IntPtr h = CreateFileW(path, 0x80, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero);
        if (h == new IntPtr(-1)) { throw new Exception("cannot open " + path + ": " + Marshal.GetLastWin32Error()); }
        try { return FinalPath(h); } finally { CloseHandle(h); }
    }
}
'@
    $source = ($source + $win).Replace('__LIB__', $Library)
    if ($Cache) { $script:BhInterop = Import-BhInterop $source $Cache; return }
    Add-Type -TypeDefinition $source
    $script:BhInterop = 'compiled'
}
function Get-BhSha256([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '') } finally { $sha.Dispose() }
}
function Import-BhInterop([string]$Source, [string]$Dir) {
    $dll = Join-Path $Dir 'interop.dll'
    $pin = Join-Path $Dir 'interop.sha256'
    $want = Get-BhSha256 ([Text.Encoding]::UTF8.GetBytes($Source))
    $dirOk = $false
    try {
        $dirOk = -not (Get-BhUntrusted $Dir $script:BhPrivateMask)
        if ($dirOk -and (Test-Path -LiteralPath $dll -PathType Leaf) -and (Test-Path -LiteralPath $pin -PathType Leaf) -and
            -not (Get-BhUntrusted $dll $script:BhPrivateMask) -and -not (Get-BhUntrusted $pin $script:BhPrivateMask)) {
            $bytes = [IO.File]::ReadAllBytes($dll)
            if ([IO.File]::ReadAllText($pin) -ceq "$want $(Get-BhSha256 $bytes)") {
                [void][Reflection.Assembly]::Load($bytes)
                return 'cache'
            }
        }
    } catch { }
    if (-not $dirOk) { Add-Type -TypeDefinition $Source; return 'compiled' }
    $tmp = Join-Path $Dir 'tmp'
    if (-not (Test-Path -LiteralPath $tmp)) { New-Item -ItemType Directory -Path $tmp | Out-Null }
    Get-ChildItem -LiteralPath $tmp -Filter 'interop-*.dll' -Force -File | ForEach-Object { try { [IO.File]::Delete($_.FullName) } catch { } }
    $out = Join-Path $tmp "interop-$([Guid]::NewGuid().ToString('N')).dll"
    Add-Type -TypeDefinition $Source -OutputAssembly $out
    try { $bytes = [IO.File]::ReadAllBytes($out) } finally { try { [IO.File]::Delete($out) } catch { } }
    if (-not ('RelianBhSqlite' -as [type])) { [void][Reflection.Assembly]::Load($bytes) }
    try {
        foreach ($f in $dll, $pin) { [IO.File]::Delete($f) }
        foreach ($w in @(@($dll, $bytes), @($pin, [Text.Encoding]::ASCII.GetBytes("$want $(Get-BhSha256 $bytes)")))) {
            $f = [IO.File]::Open($w[0], [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try { $f.Write($w[1], 0, $w[1].Length) } finally { $f.Dispose() }
        }
    } catch { }
    'compiled'
}
function Get-BhUntrusted([string]$Path, [long]$Mask) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return "$Path is a link" }
    $sddl = [string](& $script:BhReadSddl $Path)
    $owner = [regex]::Match($sddl, '^O:([^:]+?)(?=[GDS]:|$)').Groups[1].Value
    if ($script:BhTrusted -notcontains $owner) { return "$Path is owned by '$owner'" }
    $dacl = [regex]::Match($sddl, 'D:[^(]*(\(.*?\))*(?=S:|$)').Value
    if (-not $dacl -or $dacl -match '^D:[A-Z]*NO_ACCESS_CONTROL') { return "$Path has no access list (everyone has full access)" }
    foreach ($m in [regex]::Matches($dacl, '\((A|OA);([^;]*);([^;]*);[^;]*;[^;]*;([^;)]+)')) {
        if (($m.Groups[2].Value -match 'IO' -and -not ($Mask -band 0x1)) -or $script:BhTrusted -contains $m.Groups[4].Value) { continue }
        $rights = $m.Groups[3].Value
        [long]$bits = 0
        if ($rights -match '^0x[0-9a-fA-F]+$') { $bits = [Convert]::ToInt64($rights.Substring(2), 16) }
        else { for ($i = 0; $i + 1 -lt $rights.Length; $i += 2) { $c = $rights.Substring($i, 2); if ($script:BhRightCodes.ContainsKey($c)) { $bits = $bits -bor $script:BhRightCodes[$c] } } }
        if ($bits -band $Mask) { return "$Path gives $($m.Groups[4].Value) $rights" }
    }
}
function Get-BhUntrustedChild([string]$Dir) {
    $tmp = Join-Path $Dir 'tmp'
    $kids = @(Get-ChildItem -LiteralPath $Dir -Force)
    if ((Test-Path -LiteralPath $tmp -PathType Container) -and -not (Test-BhLink (Get-Item -LiteralPath $tmp -Force))) { $kids += @(Get-ChildItem -LiteralPath $tmp -Force) }
    foreach ($k in $kids) {
        $why = Get-BhUntrusted $k.FullName $script:BhPrivateMask
        if ($why) { return $why }
    }
}
function Get-BhUntrustedAncestor([string]$Dir) {
    $parent = Split-Path $Dir
    foreach ($a in $parent, (Split-Path $parent)) {
        if (-not $a -or -not (Test-Path -LiteralPath $a)) { continue }
        $why = Get-BhUntrusted $a $script:BhReplaceMask
        if ($why) { return $why }
    }
}
function Lock-BhRoot([string]$Dir) {
    $parent = Split-Path $Dir
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $why = Get-BhUntrustedAncestor $Dir
    if ($why) { throw "Refusing $($Dir): $why" }
    $why = $null
    if (Test-Path -LiteralPath $Dir) {
        $why = Get-BhUntrusted $Dir $script:BhPrivateMask
        if (-not $why) { $why = Get-BhUntrustedChild $Dir }
    }
    if ($why) {
        $old = "$Dir.old-$((Get-Date).ToString('yyyyMMddHHmmss'))-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
        [IO.Directory]::Move($Dir, $old)
        $script:BhSetAside.Add("set aside $Dir as $($old) ($why); an administrator should inspect it and delete it by hand")
    }
    if (-not (Test-Path -LiteralPath $Dir)) { & $script:BhNewLockedDir $Dir $script:BhDirSddl }
    $why = Get-BhUntrusted $Dir $script:BhPrivateMask
    if ($why) { throw "Refusing $($Dir): lock failed, $why" }
}
function Limit-BhText([string]$Text, [int]$Max) {
    if ($null -eq $Text) { return '' }
    if ($Text.Length -le $Max) { return $Text }
    if ([char]::IsHighSurrogate($Text[$Max - 1])) { $Max-- }
    $Text.Substring(0, $Max)
}
function ConvertTo-BhUrl([string]$Url) {
    if ([string]::IsNullOrEmpty($Url)) { return '' }
    $m = [regex]::Match($Url, '^([A-Za-z][A-Za-z0-9+.-]*):(//)?')
    if (-not $m.Success) { return '' }
    if (-not $m.Groups[2].Success) { return $m.Groups[1].Value.ToLowerInvariant() + ':' }
    $rest = $Url.Substring($m.Length) -replace '[?#][\s\S]*$', ''
    $slash = $rest.IndexOf('/')
    $authority = if ($slash -lt 0) { $rest } else { $rest.Substring(0, $slash) }
    $path = if ($slash -lt 0) { '' } else { $rest.Substring($slash) }
    $at = $authority.LastIndexOf('@')
    if ($at -ge 0) { $authority = $authority.Substring($at + 1) }
    Limit-BhText ($m.Groups[1].Value.ToLowerInvariant() + '://' + $authority + $path) $script:BhMaxUrl
}
function Format-BhLine($Visit, [string]$Upn = '') {
    $o = [ordered]@{
        ts      = $Visit.Ts
        browser = $Visit.Browser
        user    = Limit-BhText $Visit.User $script:BhMaxName
    }
    if ($Upn) { $o.upn = $Upn }
    $o.profile = Limit-BhText $Visit.Profile $script:BhMaxName
    $o.url = ConvertTo-BhUrl $Visit.Url
    $o.title = Limit-BhText $Visit.Title $script:BhMaxTitle
    $o.type = $Visit.Type
    ConvertTo-Json -InputObject ([ordered]@{ browser_history = $o }) -Compress -Depth 3
}
function Get-BhUpn([string]$UserDir) {
    $sep = [char[]]@('\', '/')
    if ($null -eq $script:BhSidOf) {
        $script:BhSidOf = @{}
        $pl = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
        try {
            foreach ($sid in @(& $script:BhRegKeys $pl)) {
                if ($sid -notmatch '^S-1-[0-9]+(-[0-9]+)+$') { continue }
                $path = [string](& $script:BhRegValue "$pl\$sid" 'ProfileImagePath')
                if (-not $path) { continue }
                $k = [Environment]::ExpandEnvironmentVariables($path).TrimEnd($sep)
                $script:BhSidOf[$k] = if ($script:BhSidOf.ContainsKey($k)) { '' } else { $sid }
            }
        } catch { $script:BhSidOf = @{} }
    }
    $sid = $script:BhSidOf[$UserDir.TrimEnd($sep)]
    if (-not $sid) { return '' }
    if (-not $script:BhUpnOf.ContainsKey($sid)) {
        $names = @(@(try {
            [string](& $script:BhRegValue "HKLM:\SOFTWARE\Microsoft\IdentityStore\Cache\$sid\IdentityCache\$sid" 'UserName')
            $lc = 'HKLM:\SOFTWARE\Microsoft\IdentityStore\LogonCache'
            foreach ($p in @(& $script:BhRegKeys $lc)) { [string](& $script:BhRegValue "$lc\$p\Sid2Name\$sid" 'IdentityName') }
        } catch { }) | Where-Object { $_ } | Sort-Object -Unique)
        $n = if ($names.Count -eq 1) { [string]$names[0] } else { '' }
        $script:BhUpnOf[$sid] = if ($n.Length -le 256 -and $n -match '^[^@\s\\/]+@[^@\s\\/]+\.[^@\s\\/]+$') { $n } else { '' }
    }
    $script:BhUpnOf[$sid]
}
function Test-BhLink($Item) { [bool]($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) }
function Get-BhDb($Dir, [string]$Name, [string]$UserDir) {
    $db = Join-Path $Dir.FullName $Name
    if (-not (Test-Path -LiteralPath $db -PathType Leaf)) { return $null }
    $p = $db
    while ($p.Length -gt $UserDir.Length) {
        if (Test-BhLink (Get-Item -LiteralPath $p -Force)) { return $null }
        $p = Split-Path $p
    }
    $db
}
function Get-BhProfiles([string]$UsersRoot, $Errors, [string]$Start = '') {
    $sep = [IO.Path]::DirectorySeparatorChar
    if (-not (Test-Path -LiteralPath $UsersRoot -PathType Container)) { throw "users folder $UsersRoot not found" }
    $startUser = $Start.Split('|')[0]
    $all = @(Get-ChildItem -LiteralPath $UsersRoot -Directory -Force | Sort-Object Name)
    $first = 0
    for ($i = 0; $i -lt $all.Count; $i++) { if ($all[$i].Name -eq $startUser) { $first = $i } }
    if ($all.Count) { $all = @($all[$first..($all.Count - 1)]) + @(if ($first) { $all[0..($first - 1)] }) }
    $cut = { param($Position) $script:BhDiscoveryCut = $true; $script:BhDiscoveryNext = $Position }
    foreach ($u in $all) {
        if (Test-BhOutOfTime $script:BhDiscoverySeconds) { & $cut $(if ($u.Name -eq $startUser -and $Start) { $Start } else { $u.Name }); return }
        if (Test-BhLink $u) { continue }
        $resumeAt = if ($u.Name -eq $startUser -and $Start.Contains('|')) { $Start } else { '' }
        try {
            $real = [string](& $script:BhDirPath $u.FullName)
            foreach ($browser in @($script:BhChromium.Keys) + 'firefox') {
                $bpos = "$($u.Name)|$browser|"
                if ($resumeAt -and -not $resumeAt.StartsWith($bpos)) { continue }
                $skipTo = if ($resumeAt -and $resumeAt -ne $bpos) { $resumeAt } else { '' }
                $resumeAt = ''
                if (Test-BhOutOfTime $script:BhDiscoverySeconds) { & $cut $bpos; return }
                if ($browser -eq 'firefox') {
                    $base = Join-Path $u.FullName ($script:BhFirefox.Replace('\', $sep))
                    if (-not (Test-Path -LiteralPath $base -PathType Container)) { continue }
                    $dirs = @(Get-ChildItem -LiteralPath $base -Directory -Force | Sort-Object Name)
                    $kind = 'firefox'; $file = 'places.sqlite'
                } else {
                    $base = Join-Path $u.FullName ($script:BhChromium[$browser].Replace('\', $sep))
                    if (-not (Test-Path -LiteralPath $base -PathType Container)) { continue }
                    $dirs = @(Get-Item -LiteralPath $base -Force) + @(Get-ChildItem -LiteralPath $base -Directory -Force | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' } | Sort-Object Name)
                    $kind = 'chromium'; $file = 'History'
                }
                if ($skipTo -and -not @($dirs | Where-Object { "$bpos$($_.Name)" -eq $skipTo })) { $skipTo = '' }
                foreach ($d in $dirs) {
                    $pos = "$bpos$($d.Name)"
                    if ($skipTo) { if ($pos -ne $skipTo) { continue }; $skipTo = '' }
                    if (Test-BhOutOfTime $script:BhDiscoverySeconds) { & $cut $pos; return }
                    $db = Get-BhDb $d $file $u.FullName
                    if ($db) { [pscustomobject]@{ Browser = $browser; Kind = $kind; User = $u.Name; Profile = $d.Name; Db = $db; UserDir = $u.FullName; RealUserDir = $real } }
                }
            }
        } catch {
            $Errors.Add("profiles $($u.Name): $($_.Exception.Message)")
        }
    }
}
function Test-BhOutOfTime([double]$Limit = $script:BhRunSeconds) { $null -ne $script:BhRunClock -and $script:BhRunClock.Elapsed.TotalSeconds -ge [Math]::Min($Limit, $script:BhTaskLeft) }
function Get-BhRunBudget { [Math]::Min([double]$script:BhRunSeconds, $script:BhTaskLeft) }
function Test-BhBudgetError($Exception) {
    for ($e = $Exception; $null -ne $e; $e = $e.InnerException) { if ($e -is [RelianBhBudgetException]) { return $true } }
    $false
}
function Get-BhEpoch([string]$Kind) {
    if ($Kind -eq 'chromium') { return [DateTime]::new(1601, 1, 1, 0, 0, 0, [DateTimeKind]::Utc) }
    [DateTime]::new(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
}
function Get-BhNow([string]$Kind, $At = $null) {
    $now = if ($At) { $At } elseif ($script:BhNow) { $script:BhNow } else { [DateTime]::UtcNow }
    [long](($now - (Get-BhEpoch $Kind)).Ticks / 10)
}
function Copy-BhShared([string]$From, [string]$To, [string]$RealUserDir) {
    if (Test-BhOutOfTime) { throw [RelianBhBudgetException]::new("time budget reached before copying $From") }
    $src = [IO.File]::Open($From, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    try {
        $real = [string](& $script:BhHandlePath $src)
        $inside = $RealUserDir.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        if (-not $real.StartsWith($inside, [StringComparison]::OrdinalIgnoreCase)) { throw "$From is outside the user's profile (it opened $real)" }
        if ($src.Length -gt $script:BhCopyLeft) { throw "$From is over the size cap ($($src.Length) bytes, $($script:BhCopyLeft) left for this profile)" }
        $dst = [IO.File]::Open($To, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $buf = New-Object byte[] 1048576
            while (($n = $src.Read($buf, 0, $buf.Length)) -gt 0) {
                $script:BhCopyLeft -= $n
                if ($script:BhCopyLeft -lt 0) { throw "$From grew over the size cap while it was copied" }
                if (Test-BhOutOfTime) { throw [RelianBhBudgetException]::new("time budget reached while copying $From") }
                $dst.Write($buf, 0, $n)
            }
        } finally { $dst.Dispose() }
    } finally { $src.Dispose() }
}
function Get-BhStamp([string]$Db) {
    $m = Get-Item -LiteralPath $Db -Force
    $j = 0
    if (Test-Path -LiteralPath "$Db-journal" -PathType Leaf) { $j = (Get-Item -LiteralPath "$Db-journal" -Force).Length }
    "$($m.Length)|$($m.LastWriteTimeUtc.Ticks)|$j"
}
function Get-BhFileStamp([string]$Db) {
    @(foreach ($f in $Db, "$Db-wal", "$Db-journal") {
        if (Test-Path -LiteralPath $f -PathType Leaf) { $i = Get-Item -LiteralPath $f -Force; "$($i.Length):$($i.LastWriteTimeUtc.Ticks)" } else { '-' }
    }) -join '|'
}
function Get-BhHead([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    $f = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    try { $b = New-Object byte[] 32; $n = $f.Read($b, 0, 32); [BitConverter]::ToString($b, 0, $n) } finally { $f.Dispose() }
}
function Read-BhVisits($Profile, [long]$After, [long]$AfterId, [string]$Tmp) {
    $copy = Join-Path $Tmp 'h.db'
    $parts = '', '-wal', '-journal', '-shm'
    $u = $Profile.RealUserDir
    $script:BhCopyLeft = $script:BhMaxCopyBytes
    try {
        for ($try = 1; ; $try++) {
            foreach ($s in $parts) { Remove-Item -LiteralPath "$copy$s" -Force -ErrorAction SilentlyContinue }
            $stamp = Get-BhStamp $Profile.Db
            foreach ($s in '-wal', '-journal') {
                if (Test-Path -LiteralPath "$($Profile.Db)$s" -PathType Leaf) { Copy-BhShared "$($Profile.Db)$s" "$copy$s" $u }
            }
            $before = Get-BhHead "$copy-wal"
            Copy-BhShared $Profile.Db $copy $u
            Remove-Item -LiteralPath "$copy-wal" -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath "$($Profile.Db)-wal" -PathType Leaf) { Copy-BhShared "$($Profile.Db)-wal" "$copy-wal" $u }
            if ((Get-BhHead "$copy-wal") -eq $before -and (Get-BhStamp $Profile.Db) -eq $stamp) { break }
            if ($try -ge 3) { throw 'the history file changed during every copy' }
        }
        if ($Profile.Kind -eq 'chromium') {
            $sql = 'SELECT v.visit_time, u.url, u.title, v.transition, v.id FROM visits v JOIN urls u ON u.id = v.url WHERE (v.visit_time > ?1 OR (v.visit_time = ?1 AND v.id > ?3)) AND (v.transition & 255) <> 3 AND (v.transition & 0x20000000) <> 0 ORDER BY v.visit_time, v.id LIMIT ?2'
        } else {
            $sql = 'SELECT h.visit_date, p.url, p.title, h.visit_type, h.id FROM moz_historyvisits h JOIN moz_places p ON p.id = h.place_id WHERE (h.visit_date > ?1 OR (h.visit_date = ?1 AND h.id > ?3)) AND NOT EXISTS (SELECT 1 FROM moz_historyvisits r WHERE r.from_visit = h.id AND r.visit_type IN (5, 6)) ORDER BY h.visit_date, h.id LIMIT ?2'
        }
        $db = [RelianBhSqlite]::Open($copy, $false)
        try {
            [void][RelianBhSqlite]::Query($db, 'PRAGMA trusted_schema=OFF', [object[]]@())
            $left = Get-BhRunBudget
            if ($script:BhRunClock) { $left = [Math]::Max(0, $left - $script:BhRunClock.Elapsed.TotalSeconds) }
            [RelianBhSqlite]::Guard($db, [DateTime]::UtcNow.AddSeconds($left), $script:BhSqlMaxLength)
            $rows = [RelianBhSqlite]::Query($db, $sql, [object[]]@($After, [long]$script:BhMaxRowsPerProfile, $AfterId))
        } finally { [RelianBhSqlite]::Close($db) }
    } finally {
        foreach ($s in $parts) { Remove-Item -LiteralPath "$copy$s" -Force -ErrorAction SilentlyContinue }
    }
    $epoch = Get-BhEpoch $Profile.Kind
    foreach ($r in $rows) {
        [long]$t = $r[0]
        [long]$code = 0
        if ($null -ne $r[3]) { $code = $r[3] }
        $type = ''
        if ($Profile.Kind -eq 'chromium') { $core = $code -band 0xFF; if ($core -lt $script:BhChromiumTypes.Count) { $type = $script:BhChromiumTypes[$core] } }
        elseif ($script:BhFirefoxTypes.ContainsKey([int]$code)) { $type = $script:BhFirefoxTypes[[int]$code] }
        [pscustomobject]@{
            Time = $t; Id = [long]$r[4]; Ts = $epoch.AddTicks($t * 10).ToString('yyyy-MM-ddTHH:mm:ss.ffffffZ', [Globalization.CultureInfo]::InvariantCulture)
            Browser = $Profile.Browser; User = $Profile.User; Profile = $Profile.Profile; Url = [string]$r[1]; Title = [string]$r[2]; Type = $type
        }
    }
}
function Read-BhState([string]$Path) {
    $state = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $state }
    try {
        $j = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($p in $j.profiles.PSObject.Properties) { if ([string]$p.Value -match '^\d+(:\d+)?$') { $state[$p.Name] = [string]$p.Value } }
        $r = $j.PSObject.Properties['lastRun']
        $t = [DateTime]::MinValue
        if ($r -and $r.Value -is [DateTime]) { if ($r.Value.Kind -eq [DateTimeKind]::Utc) { $t = $r.Value } }
        elseif ($r) { [void][DateTime]::TryParseExact([string]$r.Value, "yyyy-MM-dd'T'HH:mm:ss.FFFFFFF'Z'", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal', [ref]$t) }
        $now = if ($script:BhNow) { $script:BhNow } else { [DateTime]::UtcNow }
        if ($t -gt [DateTime]::MinValue -and $t -le $now) { $script:BhLastRun = $t }
        $r = $j.PSObject.Properties['resume']
        if ($r -and $r.Value) { $script:BhResume = [string]$r.Value }
        $r = $j.PSObject.Properties['discover']
        if ($r -and $r.Value) { $script:BhDiscoverFrom = [string]$r.Value }
        $r = $j.PSObject.Properties['seen']
        if ($r -and $r.Value) {
            foreach ($s in $r.Value.PSObject.Properties) {
                $m = [regex]::Match([string]$s.Value, '^([0-9]{1,19})\|((?:[0-9]+:[0-9]+|-)(?:\|(?:[0-9]+:[0-9]+|-)){2})$')
                $ticks = 0L
                if ($m.Success -and [long]::TryParse($m.Groups[1].Value, [ref]$ticks) -and $ticks -le [DateTime]::MaxValue.Ticks) {
                    $script:BhSeen[$s.Name] = [pscustomobject]@{ At = [DateTime]::new($ticks, [DateTimeKind]::Utc); Stamp = $m.Groups[2].Value }
                }
            }
        }
        $r = $j.PSObject.Properties['timeouts']
        if ($r -and $r.Value) {
            foreach ($t in $r.Value.PSObject.Properties) {
                $m = [regex]::Match([string]$t.Value, '^([0-9]{1,6})\|(.*)$')
                $n = 0
                if ($m.Success -and [int]::TryParse($m.Groups[1].Value, [Globalization.NumberStyles]::None, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) {
                    $script:BhTimeouts[$t.Name] = [pscustomobject]@{ Count = $n; Stamp = $m.Groups[2].Value }
                } else { $script:BhStateNotes.Add("dropped a malformed time-out entry for $($t.Name); its cursor is kept") }
            }
        }
    } catch {
        $script:BhStateError = "state.json unreadable, every profile starts again at now: $($_.Exception.Message)"
        $script:BhLastRun = $null
        $script:BhSeen = @{}
        return @{}
    }
    $state
}
function Write-BhLog([string]$Path, [string[]]$Lines) {
    if ($Lines.Count -eq 0) { return }
    $enc = New-Object Text.UTF8Encoding($false)
    $text = ($Lines -join "`n") + "`n"
    if ((Test-Path -LiteralPath $Path) -and ((Get-Item -LiteralPath $Path).Length + $enc.GetByteCount($text)) -gt $script:BhMaxLogBytes) {
        Move-Item -LiteralPath $Path -Destination "$Path.1" -Force
    }
    [IO.File]::AppendAllText($Path, $text, $enc)
}
function Invoke-BhCollect([string]$Root, [string]$UsersRoot) {
    if ($script:BhTaskRun) {
        $signedIn = $true
        try { $signedIn = [bool](& $script:BhSignedIn) } catch { }
        if (-not $signedIn) { return @() }
    }
    Lock-BhRoot $Root
    $lockPath = Join-Path $Root 'run.lock'
    $deadline = (Get-Date).AddMilliseconds($script:BhLockWaitMs)
    $lock = $null
    while ($null -eq $lock) {
        try {
            $lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        } catch {
            if ((Get-Date) -ge $deadline) { return @('another collection run is still going') }
            Start-Sleep -Milliseconds 250
        }
    }
    try { Invoke-BhCollectLocked $Root $UsersRoot } finally { $lock.Dispose() }
}
function Save-BhState([string]$Path, $Profiles, $Errors, $Notes, [string]$Resume) {
    $to = [ordered]@{}
    foreach ($k in $script:BhTimeouts.Keys) { $to[$k] = "$($script:BhTimeouts[$k].Count)|$($script:BhTimeouts[$k].Stamp)" }
    $seen = [ordered]@{}
    foreach ($k in $script:BhSeen.Keys) { $seen[$k] = "$($script:BhSeen[$k].At.Ticks)|$($script:BhSeen[$k].Stamp)" }
    $json = ConvertTo-Json -InputObject ([ordered]@{ lastRun = $script:BhRunStart.ToString('o'); errors = @($Errors); notes = @($Notes); resume = $Resume; discover = $script:BhDiscoveryNext; timeouts = $to; seen = $seen; profiles = $Profiles }) -Depth 3
    [IO.File]::WriteAllText("$Path.new", $json, (New-Object Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $Path) { [IO.File]::Replace("$Path.new", $Path, [NullString]::Value) } else { [IO.File]::Move("$Path.new", $Path) }
}
function Invoke-BhCollectLocked([string]$Root, [string]$UsersRoot) {
    $script:BhRunClock = & $script:BhNewClock
    $script:BhRunStart = if ($script:BhNow) { $script:BhNow } else { [DateTime]::UtcNow }
    $script:BhRunNow = $script:BhRunStart
    $script:BhTaskLeft = [double]::PositiveInfinity
    if ($script:BhTaskRun) { try {
        $age = ([DateTime]::UtcNow - (& $script:BhProcessStart).ToUniversalTime()).TotalSeconds
        if ($age -le $script:BhTaskLimitSeconds) { $script:BhTaskLeft = $script:BhTaskSeconds - [Math]::Max(0, $age) }
    } catch { } }
    $script:BhDiscoveryCut = $false
    $script:BhDiscoveryNext = ''
    $script:BhDiscoverFrom = ''
    $script:BhSidOf = $null
    $script:BhUpnOf = @{}
    $script:BhSeen = @{}
    $script:BhTimeouts = @{}
    $script:BhStateNotes = [Collections.Generic.List[string]]::new()
    $tmp = Join-Path $Root 'tmp'
    if (-not (Test-Path -LiteralPath $tmp)) { New-Item -ItemType Directory -Path $tmp | Out-Null }
    $statePath = Join-Path $Root 'state.json'
    $logPath = Join-Path $Root 'browser-history.json'
    $script:BhStateError = $null
    $script:BhResume = ''
    $script:BhLastRun = $null
    $old = Read-BhState $statePath
    $errors = [Collections.Generic.List[string]]::new()
    $notes = [Collections.Generic.List[string]]::new()
    if ($script:BhStateError) { $errors.Add($script:BhStateError) }
    foreach ($m in $script:BhSetAside) { $errors.Add($m) }
    $script:BhSetAside.Clear()
    foreach ($m in $script:BhStateNotes) { $notes.Add($m) }
    $new = [ordered]@{}
    foreach ($k in $old.Keys) { $new[$k] = [string]$old[$k] }
    $seen = @{}
    $discoverFrom = $script:BhDiscoverFrom
    $errorsBefore = $errors.Count
    try { $profiles = @(Get-BhProfiles $UsersRoot $errors $discoverFrom) } catch { $profiles = @(); $errors.Add("profiles: $($_.Exception.Message)") }
    if ($script:BhDiscoveryCut) {
        $notes.Add("discovery ran out of its time share at $($script:BhDiscoveryNext); it starts there next run")
    }
    if (($script:BhDiscoveryCut -or $discoverFrom.Contains('|') -or $errors.Count -gt $errorsBefore) -and $script:BhLastRun) { $script:BhRunStart = $script:BhLastRun }
    foreach ($p in $profiles) {
        $key = "$($p.Browser)|$($p.User)|$($p.Profile)"
        if (-not $old.ContainsKey($key) -and -not $new.Contains($key)) { $new[$key] = [string](Get-BhNow $p.Kind $script:BhLastRun) }
    }
    $profiles = @($profiles | Sort-Object { "$($_.Browser)|$($_.User)|$($_.Profile)" })
    $start = 0
    for ($i = 0; $i -lt $profiles.Count; $i++) { if ("$($profiles[$i].Browser)|$($profiles[$i].User)|$($profiles[$i].Profile)" -eq $script:BhResume) { $start = $i } }
    if ($profiles.Count) { $profiles = @($profiles[$start..($profiles.Count - 1)]) + @(if ($start) { $profiles[0..($start - 1)] }) }
    $resume = ''
    [long]$runBytes = 0
    $enc = New-Object Text.UTF8Encoding($false)
    for ($pi = 0; $pi -lt $profiles.Count; $pi++) {
        $p = $profiles[$pi]
        $key = "$($p.Browser)|$($p.User)|$($p.Profile)"
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        if (-not $old.ContainsKey($key) -and -not $script:BhLastRun) { continue }
        $stamp = try { Get-BhStamp $p.Db } catch { '' }
        $to = $script:BhTimeouts[$key]
        if ($to -and $to.Count -ge $script:BhMaxTimeouts -and $to.Stamp -eq $stamp) {
            if ($errors.Count -lt 20) { $errors.Add("$($key): skipped, its copy ran out of time $($script:BhMaxTimeouts) runs in a row; it is read again once its history file changes") }
            continue
        }
        $fileStamp = try { Get-BhFileStamp $p.Db } catch { '' }
        $last = $script:BhSeen[$key]
        if ($fileStamp -and $last -and $last.Stamp -eq $fileStamp -and $script:BhRunNow -ge $last.At -and ($script:BhRunNow - $last.At).TotalMinutes -lt $script:BhFullReadMinutes) { continue }
        [void]$script:BhSeen.Remove($key)
        if (Test-BhOutOfTime) { $notes.Add("time budget reached at $($key); it and the profiles after it wait for the next run"); $resume = $key; break }
        $cur = $new[$key].Split(':')
        [long]$mark = $cur[0]
        [long]$markId = 0
        if ($cur.Count -gt 1) { $markId = $cur[1] }
        $chunk = [Collections.Generic.List[string]]::new()
        $full = $false
        $complete = $false
        try {
            $visits = @(Read-BhVisits $p $mark $markId $tmp)
            $complete = $visits.Count -lt $script:BhMaxRowsPerProfile
            $upn = if ($visits.Count) { Get-BhUpn $p.UserDir } else { '' }
            foreach ($v in $visits) {
                if ($v.Url -notmatch '^(https?|file):') { $mark = $v.Time; $markId = $v.Id; continue }
                $line = Format-BhLine $v $upn
                $bytes = $enc.GetByteCount($line) + 1
                if ($runBytes -gt 0 -and $runBytes + $bytes -gt $script:BhRunBytes) { $full = $true; break }
                $chunk.Add($line)
                $runBytes += $bytes
                $mark = $v.Time; $markId = $v.Id
            }
        } catch {
            if (Test-BhBudgetError $_.Exception) {
                $n = if ($to -and $to.Stamp -eq $stamp) { $to.Count + 1 } else { 1 }
                if ((Get-BhRunBudget) -lt $script:BhRunSeconds) { $n-- }
                $script:BhTimeouts[$key] = [pscustomobject]@{ Count = $n; Stamp = $stamp }
                $resume = $profiles[($pi + 1) % $profiles.Count]
                $resume = "$($resume.Browser)|$($resume.User)|$($resume.Profile)"
                $notes.Add("time budget reached at $($key) ($n in a row); the next run starts after it")
                Save-BhState $statePath $new $errors $notes $resume
                break
            }
            if ($errors.Count -lt 20) { $errors.Add("$($key): $($_.Exception.Message)") }
        }
        [void]$script:BhTimeouts.Remove($key)
        Write-BhLog $logPath $chunk.ToArray()
        $new[$key] = "$($mark):$($markId)"
        if ($complete -and -not $full -and $fileStamp) { $script:BhSeen[$key] = [pscustomobject]@{ At = $script:BhRunNow; Stamp = $fileStamp } }
        if ($full) { $notes.Add("output budget reached at $($key); the rest follows next run"); $resume = $key }
        Save-BhState $statePath $new $errors $notes $resume
        if ($full) { break }
    }
    Save-BhState $statePath $new $errors $notes $resume
    $script:BhRunClock = $null
    $errors.ToArray()
}
function Invoke-BhInstall([string]$Root, [string]$UsersRoot) {
    Lock-BhRoot $Root
    $target = Join-Path $Root 'Invoke-BrowserHistory.ps1'
    $bytes = [IO.File]::ReadAllBytes($script:BhSelf)
    if ($script:BhSelf -ne $target) {
        if (Test-Path -LiteralPath $target) { [IO.File]::Delete($target) }
        $f = [IO.File]::Open($target, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $f.Write($bytes, 0, $bytes.Length) } finally { $f.Dispose() }
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $want = [BitConverter]::ToString($sha.ComputeHash($bytes)) } finally { $sha.Dispose() }
    $why = Get-BhUntrusted $target $script:BhPrivateMask
    if ($why -or (Get-FileHash -Algorithm SHA256 -LiteralPath $target).Hash -ne $want.Replace('-', '')) { throw "install stopped: $target is not the private copy it should be $why" }
    $script:BhTaskRun = $false
    $errors = @(Invoke-BhCollect $Root $UsersRoot)
    $fatal = @($errors | Where-Object { $_ -like 'profiles: *' -or $_ -like 'another collection run*' })
    if ($fatal.Count) { throw "install stopped: $($fatal -join '; ')" }
    & $script:BhRegisterTask $target "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$target`" -Action Collect -Root `"$Root`" -UsersRoot `"$UsersRoot`""
    $errors
}
function Invoke-BhUninstall([string]$Root) {
    & $script:BhUnregisterTask
    $why = Get-BhUntrustedAncestor $Root
    if ($why) { throw "Not removing $($Root): $why; nothing was touched" }
    $leaf = Split-Path -Leaf $Root
    $parent = Split-Path $Root
    $olds = @()
    if (Test-Path -LiteralPath $parent -PathType Container) {
        $olds = @(Get-ChildItem -LiteralPath $parent -Force | Where-Object { $_.Name -like "$leaf.old-*" } | ForEach-Object FullName)
    }
    if (Test-Path -LiteralPath $Root) {
        $why = Get-BhUntrusted $Root $script:BhPrivateMask
        if (-not $why) { $why = Get-BhUntrustedChild $Root }
        if ($why) { throw "Not removing $($Root): $why" }
        foreach ($n in 'Invoke-BrowserHistory.ps1', 'browser-history.json', 'browser-history.json.1', 'state.json', 'state.json.new', 'run.lock', 'interop.dll', 'interop.sha256') {
            $p = Join-Path $Root $n
            if (Test-Path -LiteralPath $p) { [IO.File]::Delete($p) }
        }
        $tmp = Join-Path $Root 'tmp'
        if (Test-Path -LiteralPath $tmp) {
            foreach ($f in @(Get-ChildItem -LiteralPath $tmp -Force -File)) { if (-not (Test-BhLink $f)) { [IO.File]::Delete($f.FullName) } }
            if (-not (Get-ChildItem -LiteralPath $tmp -Force)) { [IO.Directory]::Delete($tmp, $false) }
        }
        if (-not (Get-ChildItem -LiteralPath $Root -Force)) { [IO.Directory]::Delete($Root, $false) }
    }
    $olds
}
function Enter-BhRoot([string]$Dir) {
    Lock-BhRoot $Dir
    $env:TEMP = $env:TMP = Join-Path $Dir 'tmp'
    if (-not (Test-Path -LiteralPath $env:TEMP)) { New-Item -ItemType Directory -Path $env:TEMP | Out-Null }
    Initialize-BhSqlite -Cache $Dir
}
if ($env:RELIAN_DEPLOY_TEST -eq '1') {
    return
}
try {
    switch ($Action) {
        'Install' {
            Enter-BhRoot $Root
            foreach ($e in @(Invoke-BhInstall $Root $UsersRoot)) { Write-Output "first run: $e" }
            Write-Output 'Relian browser history installed'
            exit 0
        }
        'Uninstall' {
            foreach ($o in @(Invoke-BhUninstall $Root)) { Write-Output "left for an administrator to inspect and delete by hand: $o" }
            Write-Output 'Relian browser history removed'
            exit 0
        }
        'Collect' {
            Enter-BhRoot $Root
            $script:BhTaskRun = $true
            $errors = @(Invoke-BhCollect $Root $UsersRoot)
            if ($errors.Count) { [Console]::Error.WriteLine(($errors -join "`n")); exit 1 }
            exit 0
        }
        default { [Console]::Error.WriteLine("Unknown -Action '$Action' (Install, Uninstall or Collect)"); exit 2 }
    }
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
